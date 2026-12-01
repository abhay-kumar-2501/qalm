// Probe: AppleSMC key reads via its IOKit user client (U). READ-ONLY: only commands 5 (read), 8 (key at index), 9 (key info) are issued.
// Run: swift smc.swift [prefixes...]   e.g. swift smc.swift T P F B
import Foundation
import IOKit

struct SMCParam {  // matches the kernel's SMCParamStruct layout (80 bytes)
    var key: UInt32 = 0
    var vers = (UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt16(0))
    var pLimit = (UInt16(0), UInt16(0), UInt32(0), UInt32(0), UInt32(0))
    var dataSize: UInt32 = 0, dataType: UInt32 = 0, dataAttributes: UInt8 = 0
    var pad = (UInt8(0), UInt8(0), UInt8(0))  // C pads keyInfo to 12 bytes
    var result: UInt8 = 0, status: UInt8 = 0, data8: UInt8 = 0, data32: UInt32 = 0
    var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
}
func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
func str(_ v: UInt32) -> String { String(bytes: [24, 16, 8, 0].map { UInt8((v >> $0) & 0xff) }, encoding: .ascii) ?? "?" }

var conn: io_connect_t = 0
let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
precondition(svc != 0, "AppleSMC not found")
precondition(MemoryLayout<SMCParam>.stride == 80 && MemoryLayout<SMCParam>.offset(of: \SMCParam.result) == 40)
let kr = IOServiceOpen(svc, mach_task_self_, 0, &conn)
print("IOServiceOpen(AppleSMC) =", kr == KERN_SUCCESS ? "OK" : String(kr, radix: 16))

func call(_ input: inout SMCParam) -> SMCParam? {
    var out = SMCParam(); var size = MemoryLayout<SMCParam>.stride
    let r = IOConnectCallStructMethod(conn, 2, &input, MemoryLayout<SMCParam>.stride, &out, &size)
    return r == KERN_SUCCESS && out.result == 0 ? out : nil
}
func info(_ key: UInt32) -> (UInt32, UInt32)? {
    var i = SMCParam(); i.key = key; i.data8 = 9
    guard let o = call(&i) else { return nil }; return (o.dataSize, o.dataType)
}
func read(_ key: UInt32) -> (String, [UInt8])? {
    guard let (size, type) = info(key) else { return nil }
    var i = SMCParam(); i.key = key; i.dataSize = size; i.data8 = 5
    guard let o = call(&i) else { return nil }
    var b = o.bytes
    let arr = withUnsafeBytes(of: &b) { Array($0.prefix(Int(size))) }
    return (str(type), arr)
}
func decode(_ type: String, _ b: [UInt8]) -> String {
    switch type {
    case "flt ": return b.count == 4 ? String(format: "%.3f", b.withUnsafeBytes { $0.load(as: Float.self) }) : "?"
    case "ui8 ": return "\(b[0])"
    case "ui16": return "\(UInt16(b[1]) << 8 | UInt16(b[0]))"  // Apple silicon SMC is little-endian
    case "ui32": return "\(b.prefix(4).reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) })"
    case "flag": return b[0] == 0 ? "false" : "true"
    case "sp78": return String(format: "%.2f", Double(Int16(bitPattern: UInt16(b[0]) << 8 | UInt16(b[1]))) / 256)
    case "fpe2": return String(format: "%.0f", Double(UInt16(b[0]) << 8 | UInt16(b[1])) / 4)
    default: return b.map { String(format: "%02x", $0) }.joined()
    }
}
guard let (_, cnt) = read(fourCC("#KEY")) else { print("cannot read #KEY"); exit(1) }
let count = cnt.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
print("SMC key count:", count)
let prefixes = CommandLine.arguments.dropFirst().isEmpty ? ["T"] : Array(CommandLine.arguments.dropFirst())
var shown = 0
for idx in 0..<count {
    var i = SMCParam(); i.data8 = 8; i.data32 = idx
    guard let o = call(&i) else { continue }
    let k = str(o.key)
    guard prefixes.contains(where: { k.hasPrefix($0) }) else { continue }
    if let (t, b) = read(o.key) {
        let d = decode(t, b)
        // Filter to plausible values for temperatures
        print("  \(k) [\(t)] = \(d)"); shown += 1
    }
}
print("shown:", shown)
IOServiceClose(conn)
