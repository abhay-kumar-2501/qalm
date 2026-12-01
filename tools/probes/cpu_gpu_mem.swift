// Probe: CPU per-core load, clusters, freq tables, GPU utilization, memory. Read-only. Run: swift cpu_gpu_mem.swift
import Foundation
import IOKit
import Darwin

func sysctlStr(_ n: String) -> String { var s = 0; sysctlbyname(n, nil, &s, nil, 0); var b = [CChar](repeating: 0, count: s); sysctlbyname(n, &b, &s, nil, 0); return String(cString: b) }
func sysctlInt(_ n: String) -> Int64 { var v: Int64 = 0; var s = 8; return sysctlbyname(n, &v, &s, nil, 0) == 0 ? v : -1 }

print("== sysctl (P) ==")
print("  brand:", sysctlStr("machdep.cpu.brand_string"), " model:", sysctlStr("hw.model"))
for n in ["hw.nperflevels", "hw.perflevel0.physicalcpu", "hw.perflevel1.physicalcpu", "hw.perflevel0.l2cachesize", "hw.perflevel1.l2cachesize", "hw.memsize", "hw.pagesize"] { print("  \(n) =", sysctlInt(n)) }
print("  perflevel0.name:", sysctlStr("hw.perflevel0.name"), " perflevel1.name:", sysctlStr("hw.perflevel1.name"))
var la = [Double](repeating: 0, count: 3); getloadavg(&la, 3); print("  loadavg:", la.map { String(format: "%.2f", $0) })
var sw = xsw_usage(); var sws = MemoryLayout<xsw_usage>.size; sysctlbyname("vm.swapusage", &sw, &sws, nil, 0)
print(String(format: "  swap used %.0f MB of %.0f MB", Double(sw.xsu_used) / 1048576, Double(sw.xsu_total) / 1048576))
print("  kern.memorystatus_vm_pressure_level =", sysctlInt("kern.memorystatus_vm_pressure_level"), "(1 normal, 2 warn, 4 critical)")
print("  kern.memorystatus_level (free %) =", sysctlInt("kern.memorystatus_level"))

func ticks() -> [[UInt32]] {
    var n: natural_t = 0; var info: processor_info_array_t?; var cnt: mach_msg_type_number_t = 0
    host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &n, &info, &cnt)
    defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(cnt) * 4) }
    return (0..<Int(n)).map { i in (0..<4).map { UInt32(bitPattern: info![i * 4 + $0]) } }
}
let t1 = ticks(); Thread.sleep(forTimeInterval: 1); let t2 = ticks()
print("== per-core usage over 1 s (host_processor_info, P) ==")
for (i, (a, b)) in zip(t1, t2).enumerated() {
    let d = (0..<4).map { Double(b[$0] &- a[$0]) }  // user, system, idle, nice
    let tot = d.reduce(0, +); print(String(format: "  cpu%d %5.1f%%", i, tot > 0 ? (d[0] + d[1] + d[3]) / tot * 100 : 0), terminator: i % 5 == 4 ? "\n" : "")
}
print("  (cpu0-5 = E cores, cpu6-9 = P cores on M4 per perflevel order: logical IDs list E first)")

print("== host_statistics64 VM (P) ==")
var vm = vm_statistics64(); var c = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / 4)
_ = withUnsafeMutablePointer(to: &vm) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(c)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &c) } }
let pg = Double(sysctlInt("hw.pagesize")) / 1073741824
let app = Double(vm.internal_page_count) - Double(vm.purgeable_count)
print(String(format: "  free %.2f GB  active %.2f  inactive %.2f  wired %.2f  compressor %.2f  app(internal-purgeable) %.2f  cached(external+purgeable) %.2f GB",
             Double(vm.free_count) * pg, Double(vm.active_count) * pg, Double(vm.inactive_count) * pg, Double(vm.wire_count) * pg,
             Double(vm.compressor_page_count) * pg, app * pg, Double(vm.external_page_count + vm.purgeable_count) * pg))
print("  compressions:", vm.compressions, " decompressions:", vm.decompressions, " swapins:", vm.swapins, " swapouts:", vm.swapouts)

func regProps(_ cls: String) -> [[String: Any]] {
    var it: io_iterator_t = 0; IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls), &it)
    var out: [[String: Any]] = []
    while case let s = IOIteratorNext(it), s != 0 {
        var p: Unmanaged<CFMutableDictionary>?; IORegistryEntryCreateCFProperties(s, &p, nil, 0)
        out.append(p!.takeRetainedValue() as! [String: Any]); IOObjectRelease(s)
    }
    return out
}
print("== GPU: IOAccelerator PerformanceStatistics (U) ==")
for g in regProps("IOAccelerator") {
    print("  model:", g["model"] ?? "?", " cores:", g["gpu-core-count"] ?? "?")
    if let ps = g["PerformanceStatistics"] as? [String: Any] { for (k, v) in ps.sorted(by: { $0.key < $1.key }) { print("    \(k) = \(v)") } }
}
print("== CPU/GPU DVFS tables from pmgr (U) ==")
var it: io_iterator_t = 0
IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceNameMatching("pmgr"), &it)
while case let s = IOIteratorNext(it), s != 0 {
    var p: Unmanaged<CFMutableDictionary>?; IORegistryEntryCreateCFProperties(s, &p, nil, 0)
    let d = p!.takeRetainedValue() as! [String: Any]
    for k in d.keys.sorted() where k.hasPrefix("voltage-states") {
        guard let data = d[k] as? Data, data.count >= 8 else { continue }
        let words = data.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
        let freqs = stride(from: 0, to: words.count, by: 2).map { words[$0] }.filter { $0 > 0 }
        // Units differ by SoC generation (Hz vs kHz); print as MHz assuming Hz unless values are small.
        let mhz = freqs.map { $0 > 10_000_000 ? $0 / 1_000_000 : $0 / 1000 }
        print("  \(k): \(mhz) MHz")
    }
}
print("== GPU DVFS table from AGX 'perf-states' (U): pairs of (Hz, mV) ==")
var git: io_iterator_t = 0
IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceNameMatching("sgx"), &git)
while case let s = IOIteratorNext(git), s != 0 {
    if let data = IORegistryEntryCreateCFProperty(s, "perf-states" as CFString, nil, 0)?.takeRetainedValue() as? Data {
        let w = data.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
        print("  ", stride(from: 0, to: w.count, by: 2).map { "\(w[$0] / 1_000_000)MHz@\(w[$0 + 1])mV" }.joined(separator: " "))
    }
}
