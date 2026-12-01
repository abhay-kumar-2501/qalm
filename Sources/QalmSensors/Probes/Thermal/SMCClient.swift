import Foundation
import IOKit

/// The kernel's `SMCParamStruct` (80 bytes, `result` at offset 40). The C `keyInfo` struct is
/// padded to 12 bytes after `dataAttributes`, hence `pad`. Checked by `SMCParam.layoutIsValid`
/// before the first call; a wrong layout would make the kernel read or write past the struct.
struct SMCParam {
    var key: UInt32 = 0
    var vers: (UInt8, UInt8, UInt8, UInt8, UInt16) = (0, 0, 0, 0, 0)
    var pLimit: (UInt16, UInt16, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0)
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
    var pad: (UInt8, UInt8, UInt8) = (0, 0, 0)
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)

    static var layoutIsValid: Bool {
        MemoryLayout<SMCParam>.size == 80 && MemoryLayout<SMCParam>.stride == 80
            && MemoryLayout<SMCParam>.offset(of: \SMCParam.dataSize) == 28
            && MemoryLayout<SMCParam>.offset(of: \SMCParam.result) == 40
            && MemoryLayout<SMCParam>.offset(of: \SMCParam.data8) == 42
            && MemoryLayout<SMCParam>.offset(of: \SMCParam.data32) == 44
            && MemoryLayout<SMCParam>.offset(of: \SMCParam.bytes) == 48
    }
}

/// Read-only AppleSMC user client (spec 4.5 "SMC access"): one connection, selector 2 only, and
/// only the read (5), enumerate (8) and key-info (9) commands. There is no write path.
/// Confined to the hub's serial queue like the probe that owns it.
final class SMCClient {
    /// The only commands this client can issue.
    enum Command: UInt8 {
        case read = 5
        case keyAtIndex = 8
        case keyInfo = 9
    }

    struct KeyInfo: Equatable {
        let size: UInt32
        let type: String
    }

    private static let selector: UInt32 = 2
    private var connection: io_connect_t = 0
    private var infoCache: [UInt32: KeyInfo] = [:]
    private var keyList: [String]?

    /// Opens the connection once. False when AppleSMC is missing or the struct layout is wrong.
    func open() -> Bool {
        if connection != 0 { return true }
        guard SMCParam.layoutIsValid else { return false }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        var conn: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return false }
        connection = conn
        return true
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    private func call(_ command: Command, key: UInt32 = 0, size: UInt32 = 0, index: UInt32 = 0) -> SMCParam? {
        guard connection != 0 else { return nil }
        var input = SMCParam()
        input.key = key
        input.dataSize = size
        input.data32 = index
        input.data8 = command.rawValue
        var output = SMCParam()
        var outSize = MemoryLayout<SMCParam>.stride
        let kr = IOConnectCallStructMethod(connection, Self.selector, &input, MemoryLayout<SMCParam>.stride,
                                           &output, &outSize)
        guard kr == KERN_SUCCESS, output.result == 0 else { return nil }
        return output
    }

    func keyInfo(_ key: String) -> KeyInfo? {
        let code = FourCC.value(key)
        if let cached = infoCache[code] { return cached }
        guard let out = call(.keyInfo, key: code), out.dataSize > 0, out.dataSize <= 32 else { return nil }
        let info = KeyInfo(size: out.dataSize, type: FourCC.string(out.dataType))
        infoCache[code] = info
        return info
    }

    /// The raw bytes and type of `key`, or nil when the key does not exist.
    func readBytes(_ key: String) -> (type: String, bytes: [UInt8])? {
        guard let info = keyInfo(key), let out = call(.read, key: FourCC.value(key), size: info.size) else { return nil }
        var raw = out.bytes
        let bytes = withUnsafeBytes(of: &raw) { Array($0.prefix(Int(info.size))) }
        return (info.type, bytes)
    }

    /// The decoded numeric value of `key`.
    func number(_ key: String) -> Double? {
        guard let (type, bytes) = readBytes(key) else { return nil }
        return SMCDecode.number(type: type, bytes: bytes)
    }

    /// Every key name, enumerated once (about 2,100 calls) and cached.
    func allKeys() -> [String] {
        if let keyList { return keyList }
        var names: [String] = []
        if let (_, bytes) = readBytes("#KEY"), let count = SMCDecode.keyCount(bytes), count < 10_000 {
            names.reserveCapacity(Int(count))
            for i in 0..<count {
                if let out = call(.keyAtIndex, index: i) { names.append(FourCC.string(out.key)) }
            }
        }
        keyList = names
        return names
    }
}

/// Pure SMC value decoding, unit-tested with byte fixtures.
enum SMCDecode {
    /// Apple silicon SMC: `flt`, `ui16`, `ui32` and the signed ints are little-endian. The legacy
    /// fixed-point types `sp78` and `fpe2` keep their big-endian Intel encoding.
    static func number(type: String, bytes b: [UInt8]) -> Double? {
        switch type {
        case "flt ":
            guard b.count == 4 else { return nil }
            let bits = UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
            let v = Double(Float(bitPattern: bits))
            return v.isFinite ? v : nil
        case "ui8 ", "flag":
            return b.count >= 1 ? Double(b[0]) : nil
        case "si8 ":
            return b.count >= 1 ? Double(Int8(bitPattern: b[0])) : nil
        case "ui16":
            return b.count >= 2 ? Double(UInt16(b[0]) | UInt16(b[1]) << 8) : nil
        case "si16":
            return b.count >= 2 ? Double(Int16(bitPattern: UInt16(b[0]) | UInt16(b[1]) << 8)) : nil
        case "ui32":
            return b.count >= 4 ? Double(le32(b)) : nil
        case "si32":
            return b.count >= 4 ? Double(Int32(bitPattern: le32(b))) : nil
        case "sp78":
            return b.count >= 2 ? Double(Int16(bitPattern: UInt16(b[0]) << 8 | UInt16(b[1]))) / 256 : nil
        case "fpe2":
            return b.count >= 2 ? Double(UInt16(b[0]) << 8 | UInt16(b[1])) / 4 : nil
        default:
            return nil
        }
    }

    /// `#KEY` is the one `ui32` stored big-endian (bytes 00 00 08 51 = 2129 keys on this Mac).
    static func keyCount(_ b: [UInt8]) -> UInt32? {
        guard b.count >= 4 else { return nil }
        return UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
    }

    private static func le32(_ b: [UInt8]) -> UInt32 {
        UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
    }
}

/// Which SMC temperature keys make a cluster reading (SENSORS.md section 5).
enum SMCKeySelection {
    /// SMC key characters in their natural order: '0'…'9', 'A'…'Z', 'a'…'z'.
    static func ordinal(_ c: Character) -> Int? {
        guard let a = c.asciiValue else { return nil }
        switch a {
        case 48...57: return Int(a) - 48
        case 65...90: return Int(a) - 65 + 10
        case 97...122: return Int(a) - 97 + 36
        default: return nil
        }
    }

    /// Keys of one family (e.g. `Tp0*`, `Tp1*`) come in sets of three consecutive codes, read as
    /// instant / average / peak (community-inferred). Keys are grouped into runs of consecutive
    /// last characters (same first three characters), each run is cut into sets of three, and
    /// the lowest value of each set is returned, ordered by key.
    static func setMinima(_ readings: [String: Double]) -> [Double] {
        let sorted = readings.keys.filter { $0.count == 4 && ordinal($0.last!) != nil }
            .sorted { (a, b) in
                let pa = String(a.prefix(3)), pb = String(b.prefix(3))
                return pa != pb ? pa < pb : ordinal(a.last!)! < ordinal(b.last!)!
            }
        var runs: [[String]] = []
        for key in sorted {
            if let last = runs.last?.last, last.prefix(3) == key.prefix(3),
               ordinal(last.last!)! + 1 == ordinal(key.last!)! {
                runs[runs.count - 1].append(key)
            } else {
                runs.append([key])
            }
        }
        var minima: [Double] = []
        for run in runs {
            var start = 0
            while start < run.count {
                let set = run[start..<min(start + 3, run.count)]
                if let low = set.compactMap({ readings[$0] }).min() { minima.append(low) }
                start += 3
            }
        }
        return minima
    }

    /// The cluster temperature: the mean of the per-set minima.
    static func clusterTemperature(_ readings: [String: Double]) -> Double? {
        let minima = setMinima(readings)
        guard !minima.isEmpty else { return nil }
        return minima.reduce(0, +) / Double(minima.count)
    }

    /// Plausible die/board temperature (also drops unpopulated sensors that read 0).
    static func plausible(_ v: Double) -> Bool { v.isFinite && v > 1 && v < 130 }
}
