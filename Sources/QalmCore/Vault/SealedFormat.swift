import CryptoKit
import Foundation
import Security

/// `count` random bytes: the system CSPRNG in the app; a seeded source only in tests (internal).
typealias RandomSource = @Sendable (Int) -> Data

/// QSL1 file formats (security design 3.2). Blob: header ‖ chunk*, chunk = nonce ‖ ct(≤ 64 KiB) ‖
/// tag, AAD = header ‖ index ‖ isFinal. Records: base64(header) line, then `seq base64(nonce ‖ ct ‖
/// tag)` lines, AAD = header ‖ seq ‖ tag(seq - 1).
enum QSL1 {
    static let magic = Data("QSL1".utf8), version: UInt8 = 1, headerSize = 42, chunkSize = 65_536, overhead = 28
    enum Kind: UInt8 { case blob = 1, record = 2, key = 3 }
    /// Algorithm registry: 1 = AES-256-GCM, 2 = ChaChaPoly (reserved, not read by this build).
    static let aesGCM: UInt8 = 1, chaChaPoly: UInt8 = 2

    struct Header: Equatable {
        var kind: Kind, dataClass: DataClass, fileID: Data, keySalt: Data, epoch: UInt16
        var bytes: Data {
            magic + [version, kind.rawValue, aesGCM, dataClass.rawValue] + fileID + keySalt + [UInt8(epoch >> 8), UInt8(epoch & 0xFF)]
        }
    }

    static let systemRandom: RandomSource = { n in
        var d = Data(count: n)
        let ok = n > 0 && d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) } == errSecSuccess
        return ok ? d : Data()
    }

    /// Exactly `n` bytes from `random`, or `.io` (a short source would silently weaken keys).
    static func bytes(_ n: Int, _ random: RandomSource) throws -> Data {
        let d = random(n)
        guard d.count == n else { throw VaultError.io }
        return d
    }

    static func wipe(_ d: inout Data) {
        let n = d.count
        d.withUnsafeMutableBytes { if let p = $0.baseAddress { _ = memset_s(p, n, 0, n) } }
    }

    static func be(_ v: UInt64) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }

    static func seal(_ plain: Data, key: SymmetricKey, aad: Data, random: RandomSource) throws -> Data {
        let nonce = try bytes(12, random)
        guard let box = try? AES.GCM.seal(plain, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad),
              let sealed = box.combined else { throw VaultError.io }
        return sealed
    }

    static func open(_ sealed: Data, key: SymmetricKey, aad: Data) throws -> Data {
        do { return try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key, authenticating: aad) } catch { throw VaultError.tampered }
    }

    static func sealBlob(_ plain: Data, header: Header, key: SymmetricKey, random: RandomSource) throws -> Data {
        let h = header.bytes, count = max(1, (plain.count + chunkSize - 1) / chunkSize)
        var out = h
        for i in 0..<count {
            let lo = plain.startIndex + i * chunkSize
            out += try seal(Data(plain[lo..<min(lo + chunkSize, plain.endIndex)]), key: key,
                            aad: h + be(UInt64(i)) + [i == count - 1 ? 1 : 0], random: random)
        }
        return out
    }

    static func openBlob(_ data: Data, header: Header, key: SymmetricKey) throws -> Data {
        let b = [UInt8](data), h = header.bytes
        var out = Data(), off = headerSize, i: UInt64 = 0
        repeat {
            let n = min(chunkSize + overhead, b.count - off)
            guard n >= overhead else { throw VaultError.tampered }
            out += try open(Data(b[off..<off + n]), key: key, aad: h + be(i) + [off + n == b.count ? 1 : 0])
            off += n; i += 1
        } while off < b.count
        return out
    }

    static func recordLine(_ plain: Data, seq: UInt64, prevTag: Data, header: Data, key: SymmetricKey,
                           random: RandomSource) throws -> (line: Data, tag: Data) {
        let c = try seal(plain, key: key, aad: header + be(seq) + prevTag, random: random)
        return (Data("\(seq) \(c.base64EncodedString())\n".utf8), Data(c.suffix(16)))
    }

    static func headerLine(_ h: Header) -> Data { Data((h.bytes.base64EncodedString() + "\n").utf8) }

    struct Scan { var header: Header, records: [Data] = [], status = RecordScan.Status.intact, head: RecordReceipt?, intact: Data }

    /// Parses a record file. Only an unterminated last line (a torn append) is dropped; any other
    /// failure, the last complete line included, is tampering.
    static func scanRecords(_ data: Data, key: (Header) throws -> SymmetricKey) throws -> (Scan, SymmetricKey) {
        let b = [UInt8](data)
        guard let nl = b.firstIndex(of: 10), let hb = Data(base64Encoded: Data(b[..<nl])), hb.count == headerSize
        else { throw VaultError.tampered }
        let header = try Header(parsing: hb), k = try key(header), h = header.bytes
        guard header.kind == .record else { throw VaultError.tampered }
        var scan = Scan(header: header, head: nil, intact: Data(b[...nl])), prev = Data()
        var lines = b[(nl + 1)...].split(separator: 10, omittingEmptySubsequences: false)
        let terminated = lines.last?.isEmpty ?? true
        if terminated, !lines.isEmpty { lines.removeLast() }
        for (n, line) in lines.enumerated() {
            let f = line.split(separator: 32, omittingEmptySubsequences: false), seq = UInt64(n)
            guard f.count == 2, String(decoding: f[0], as: UTF8.self) == String(seq),
                  let c = Data(base64Encoded: Data(f[1])), let p = try? open(c, key: k, aad: h + be(seq) + prev) else {
                scan.status = n == lines.count - 1 && !terminated ? .tornTail(dropped: 1) : .tampered(atSeq: seq)
                break
            }
            prev = Data(c.suffix(16))
            scan.records.append(p); scan.head = RecordReceipt(seq: seq, tag: prev); scan.intact += Data(line) + [10]
        }
        return (scan, k)
    }
}

extension QSL1.Header {
    init(parsing data: Data) throws {
        let b = [UInt8](data.prefix(QSL1.headerSize))
        guard b.count == QSL1.headerSize, Data(b[0..<4]) == QSL1.magic, b[4] > 0 else { throw VaultError.tampered }
        guard b[4] <= QSL1.version, b[6] != QSL1.chaChaPoly else { throw VaultError.newerFormat }
        guard b[6] == QSL1.aesGCM, let kind = QSL1.Kind(rawValue: b[5]), let dc = DataClass(rawValue: b[7])
        else { throw VaultError.tampered }
        self.init(kind: kind, dataClass: dc, fileID: Data(b[8..<24]), keySalt: Data(b[24..<40]),
                  epoch: UInt16(b[40]) << 8 | UInt16(b[41]))
    }
}
