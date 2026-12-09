import Foundation
import QalmCore
import Testing
@testable import QalmSensors

/// Little-endian u32 words as registry `Data`, like `voltage-states*` and `perf-states`.
private func words(_ values: [UInt32]) -> Data {
    var data = Data()
    for v in values { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    return data
}

// Recorded on the target Mac (M4, macOS 26.5.2): IORegistry pmgr and sgx properties.
private let eSram = words([900000, 790, 1080000, 790, 1476000, 795, 1860000, 840, 2172000, 885, 2496000, 930, 2808000, 1005, 2892000, 1005])
private let ePlain = words([72817, 605, 60681, 625, 44401, 670, 35234, 735, 30173, 775, 26256, 850, 23339, 945, 22661, 945])
private let pSram = words([912000, 790, 1260000, 790, 1512000, 790, 1800000, 820, 2088000, 845, 2352000, 865, 2616000, 890,
                           2868000, 910, 3096000, 940, 3300000, 975, 3468000, 980, 3624000, 1000, 3756000, 1030, 3876000, 1060,
                           3936000, 1060, 3984000, 1060, 4044000, 1060, 4104000, 1060, 4416000, 1125, 4464000, 1125])
private let gpuPerfStates = words([0, 125, 338000000, 620, 618000000, 655, 796000000, 695, 836000000, 740, 928000000, 740,
                                   952000000, 795, 1056000000, 795, 1053000000, 855, 1170000000, 855, 1152000000, 900,
                                   1278000000, 900, 1204000000, 930, 1338000000, 930, 1326000000, 1005, 1470000000, 1005])

struct CPUTicksTests {
    typealias Core = CPUTicks.Core

    @Test func percentagesFromTickDeltas() throws {
        let before = [Core(user: 100, system: 50, idle: 800, nice: 0), Core(user: 0, system: 0, idle: 1000, nice: 0)]
        let after = [Core(user: 160, system: 70, idle: 810, nice: 10), Core(user: 0, system: 0, idle: 1100, nice: 0)]
        let load = try #require(CPUTicks.load(previous: before, current: after))
        // Core 0: user 60 + nice 10, system 20, idle 10 → 90 %. Core 1: idle only → 0 %.
        #expect(load.perCore == [90, 0])
        // Totals over 200 ticks: user 70, system 20.
        #expect(load.user == 35)
        #expect(load.system == 10)
        #expect(load.total == 45)
    }

    @Test func counterWrapUsesWrappingSubtraction() throws {
        let before = [Core(user: UInt32.max - 9, system: UInt32.max, idle: UInt32.max - 49, nice: 0)]
        let after = [Core(user: 40, system: 9, idle: 50, nice: 0)]   // +50, +10, +100
        let load = try #require(CPUTicks.load(previous: before, current: after))
        #expect(load.total == 37.5)
        #expect(load.user == 31.25)
        #expect(load.system == 6.25)
    }

    @Test func noLoadWithoutEnoughTicksOrOnCountChange() {
        let a = [Core(user: 1, system: 1, idle: 1, nice: 0), Core(user: 1, system: 1, idle: 1, nice: 0)]
        let b = [Core(user: 2, system: 1, idle: 1, nice: 0), Core(user: 1, system: 1, idle: 1, nice: 0)]   // 1 tick for 2 CPUs
        #expect(CPUTicks.load(previous: a, current: b) == nil)
        #expect(CPUTicks.load(previous: a, current: Array(a.prefix(1))) == nil)
        #expect(CPUTicks.load(previous: [], current: []) == nil)
    }

    @Test func advanceKeepsBaselineUntilALoadComesOut() {
        let a = [Core(user: 0, system: 0, idle: 0, nice: 0)]
        let tooSoon = [Core(user: 0, system: 0, idle: 0, nice: 0)]
        let later = [Core(user: 5, system: 0, idle: 5, nice: 0)]
        var baseline: [Core]? = nil
        #expect(CPUTicks.advance(&baseline, to: a) == nil)
        #expect(baseline == a)
        #expect(CPUTicks.advance(&baseline, to: tooSoon) == nil)
        #expect(baseline == a)
        #expect(CPUTicks.advance(&baseline, to: later)?.total == 50)
        #expect(baseline == later)
    }

    @Test func liveReadReturnsEveryCPU() throws {
        let ticks = try #require(CPUTicks.read())
        #expect(ticks.count == ProcessInfo.processInfo.processorCount)
    }
}

struct CoreMapTests {
    // As recorded: cluster-type is Data "E\0"/"P\0", logical-cpu-id a number.
    static var recorded: [(clusterType: Any?, logicalID: Any?)] {
        (0..<6).map { (Data([0x45, 0x00]) as Any?, NSNumber(value: $0) as Any?) } +
        (6..<10).map { (Data([0x50, 0x00]) as Any?, NSNumber(value: $0) as Any?) } }

    @Test func parsesRecordedEntries() {
        let map = CoreMap.parse(Self.recorded)
        #expect(map.count == 10)
        #expect((0..<6).allSatisfy { map[$0] == .efficiency })
        #expect((6..<10).allSatisfy { map[$0] == .performance })
        #expect(CoreMap.isComplete(map, cpuCount: 10))
        #expect(!CoreMap.isComplete(map, cpuCount: 12))
        #expect(CoreMap.text(map) == "E 0–5 · P 6–9")
    }

    @Test func acceptsStringsAndDataIDsAndDropsJunk() {
        let map = CoreMap.parse([
            ("P", Data([1, 0, 0, 0])),
            (Data([0x45, 0x00]), NSNumber(value: 0)),
            ("X", NSNumber(value: 2)),          // unknown cluster letter
            ("E", nil),                         // no id
            ("E", NSNumber(value: 1)), ("P", NSNumber(value: 1)),   // duplicate id: first wins
        ])
        #expect(map == [0: .efficiency, 1: .performance])
        #expect(!CoreMap.isComplete(map, cpuCount: 3))
    }

    @Test func groupsPerCoreLoadByMapNotByOrder() {
        // P cores first in logical order here, to prove the map (not position) decides.
        let map: [Int: CoreMap.Cluster] = [0: .performance, 1: .performance, 2: .efficiency, 3: .efficiency, 4: .efficiency]
        let loads = CoreMap.clusterLoads(perCore: [100, 50, 10, 20, 30], map: map)
        #expect(loads[.performance] == 75)
        #expect(loads[.efficiency] == 20)
        #expect(CoreMap.text(map) == "E 2–4 · P 0–1")
    }
}

struct DVFSTableTests {
    @Test func decodesKilohertzTables() throws {
        let e = DVFSTable.decode(eSram)
        #expect(e == [900, 1080, 1476, 1860, 2172, 2496, 2808, 2892])
        #expect(DVFSTable.cpuTable(e) == e)
        let p = try #require(DVFSTable.cpuTable(DVFSTable.decode(pSram)))
        #expect(p.count == 20)
        #expect(p.first == 912)
        #expect(p.last == 4464)
    }

    @Test func decodesHertzTables() {
        let mhz = DVFSTable.decode(words([600_000_000, 700, 3_228_000_000, 1000]))
        #expect(mhz == [600, 3228])
    }

    @Test func rejectsTablesThatAreNotFrequencies() {
        // The plain M4 key holds something else: decreasing and far below 100 MHz.
        #expect(DVFSTable.cpuTable(DVFSTable.decode(ePlain)) == nil)
        #expect(DVFSTable.cpuTable([]) == nil)
        #expect(DVFSTable.decode(Data([1, 2, 3])) == [])
    }

    @Test func gpuTableDropsOffEntryAndKeepsOrder() throws {
        let gpu = try #require(DVFSTable.gpuTable(DVFSTable.decode(gpuPerfStates)))
        #expect(gpu.count == 15)
        #expect(gpu.first == 338)
        #expect(gpu[6...7] == [1056, 1053])   // variants come in pairs; registry order kept
        #expect(gpu.last == 1470)
    }

    @Test func deduplicatesToSortedUniqueMHz() {
        #expect(DVFSTable.deduplicated([396, 396, 720.4, 720, 1398, 1398]) == [396, 720, 1398])
        #expect(DVFSTable.deduplicated([1056, 1053]) == [1053, 1056])
    }

    @Test func residencyWeightedAverageExcludesIdle() throws {
        let table: [Double] = [900, 1080, 1476, 1860]
        let states: [(name: String, residency: Int64)] = [("IDLE", 1_000_000), ("V0P3", 300), ("V1P2", 0), ("V2P1", 100), ("V3P0", 600)]
        // (300×900 + 100×1476 + 600×1860) / 1000 = 1533.6
        let mhz = try #require(DVFSTable.averageMHz(states: states, table: table))
        #expect(abs(mhz - 1533.6) < 1e-9)
    }

    @Test func idleOnlyOrMismatchedTableGivesNothing() {
        let table: [Double] = [900, 1080]
        #expect(DVFSTable.averageMHz(states: [("IDLE", 10), ("V0P1", 0), ("V1P0", 0)], table: table) == nil)
        #expect(DVFSTable.averageMHz(states: [("IDLE", 10), ("V0P2", 5), ("V1P1", 5), ("V2P0", 5)], table: table) == nil)
    }

    @Test func fallsBackToDeduplicatedTableWhenStatesMatchIt() throws {
        // Raw table with exact duplicate pairs (older AGX tables); the GPU reports 3 states.
        let raw: [Double] = [396, 396, 720, 720, 1398, 1398]
        let states: [(name: String, residency: Int64)] = [("OFF", 50), ("P1", 1), ("P2", 1), ("P3", 2)]
        let mhz = try #require(DVFSTable.averageMHz(states: states, table: raw))
        #expect(mhz == (396 + 720 + 2 * 1398) / 4)
    }

    @Test func clusterAverageSkipsCoresThatNeverRan() {
        #expect(DVFSTable.clusterMHz([1000, nil, 2000]) == 1500)
        #expect(DVFSTable.clusterMHz([nil, nil]) == nil)
    }

    @Test func tablesText() throws {
        let tables = DVFSTable.Tables(efficiency: DVFSTable.decode(eSram), performance: nil,
                                      gpu: DVFSTable.gpuTable(DVFSTable.decode(gpuPerfStates)))
        let text = try #require(DVFSTable.text(tables))
        #expect(text.hasPrefix("E 900–2892 MHz (8): 900 1080 1476 1860 2172 2496 2808 2892 · GPU 338–1470 MHz (15): 338 618"))
        #expect(DVFSTable.text(DVFSTable.Tables()) == nil)
    }
}

struct IOReportMathTests {
    @Test func energyUnitsScaleToJoules() {
        #expect(abs((IOReportProbe.joules(120_000_000, unit: "nJ") ?? -1) - 0.12) < 1e-12)
        #expect(abs((IOReportProbe.joules(250, unit: "mJ") ?? -1) - 0.25) < 1e-12)
        #expect(abs((IOReportProbe.joules(5_000, unit: "uJ") ?? -1) - 0.005) < 1e-12)
        #expect(abs((IOReportProbe.joules(5_000, unit: "µJ") ?? -1) - 0.005) < 1e-12)
        #expect(abs((IOReportProbe.joules(2, unit: " J ") ?? -1) - 2) < 1e-12)
        #expect(IOReportProbe.joules(1, unit: "W") == nil)
    }

    @Test func powersFromRecordedEnergyModelDelta() {
        // 1 s delta recorded on the target Mac (joules after unit scaling).
        let energy: [String: Double] = [
            "CPU Energy": 0.164, "ECPU": 0.134, "PCPU": 0.030, "GPU": 0.193, "GPU Energy": 0.120, "DRAM": 0.183,
            "DISP": 0.129, "DISPEXT": 0.008, "ANE": 0, "AMCC": 0.184, "DCS": 0.070, "ISP": 0.015, "AVE": 0.005,
            "VDEC": 0, "MSR": 0.004, "SOC_AON": 0.001, "PCIe Port 0 Energy": 0, "ECPU0": 0.028, "PCPUDTL05": 0.013,
            "GPU SRAM": 0.007, "ECPM": 0.052,
        ]
        let w = IOReportProbe.powers(energy, seconds: 0.5)
        #expect(w["cpu.power"] == 0.328)
        #expect(w["cpu.power.e"] == 0.268)
        #expect(w["cpu.power.p"] == 0.060)
        #expect(w["gpu.power"] == 0.240)   // the nJ "GPU Energy" channel, not the mJ "GPU" one
        #expect(w["soc.power.dram"] == 0.366)
        #expect(abs((w["soc.power.display"] ?? 0) - 0.274) < 1e-12)
        #expect(w["soc.power.ane"] == 0)
        // AMCC + DCS + ISP + AVE + VDEC + MSR + SOC_AON + PCIe = 0.279 J over 0.5 s.
        #expect(abs((w["soc.power.other"] ?? 0) - 0.558) < 1e-12)
    }

    @Test func powersFallBackAndOmitMissingRails() {
        let w = IOReportProbe.powers(["ECPU": 1, "PCPU": 2, "GPU": 3], seconds: 1)
        #expect(w["cpu.power"] == 3)
        #expect(w["gpu.power"] == 3)
        #expect(w["soc.power.dram"] == nil)
        #expect(w["soc.power.other"] == nil)
        #expect(IOReportProbe.powers(["ECPU": 1], seconds: 0).isEmpty)
    }

    @Test func frequenciesFromResidency() throws {
        typealias S = IOReportProbe.State
        let e = DVFSTable.decode(eSram)
        let p = DVFSTable.decode(pSram)
        let gpu = try #require(DVFSTable.gpuTable(DVFSTable.decode(gpuPerfStates)))
        func cpuStates(_ table: [Double], busy: [Int: Int64]) -> [S] {
            [S(name: "IDLE", residency: 1_000)] + table.indices.map { S(name: "V\($0)P\(table.count - 1 - $0)", residency: busy[$0] ?? 0) }
        }
        var parsed = IOReportProbe.Parsed()
        parsed.cpuCores["ECPU0"] = cpuStates(e, busy: [0: 100])            // 900
        parsed.cpuCores["ECPU1"] = cpuStates(e, busy: [7: 100])            // 2892
        parsed.cpuCores["ECPU2"] = cpuStates(e, busy: [:])                 // idle: excluded
        parsed.cpuCores["PCPU0"] = cpuStates(p, busy: [19: 3, 0: 1])        // (3×4464 + 912) / 4 = 3576
        parsed.gpu = [S(name: "OFF", residency: 500)] + gpu.indices.map { S(name: "P\($0 + 1)", residency: $0 == 0 ? 1 : 0) }
        let tables = DVFSTable.Tables(efficiency: e, performance: p, gpu: gpu)
        let f = IOReportProbe.frequencies(parsed, tables: tables)
        #expect(f["cpu.frequency.e"] == 1896)
        #expect(f["cpu.frequency.p"] == 3576)
        #expect(f["gpu.frequency"] == 338)
        #expect(IOReportProbe.tableMatches(cpuStates(e, busy: [:]), e))
        #expect(!IOReportProbe.tableMatches(cpuStates(e, busy: [:]), p))
        #expect(!IOReportProbe.tableMatches(cpuStates(e, busy: [:]), nil))
    }

    @Test func coreChannelKinds() {
        #expect(IOReportProbe.kind(ofCoreChannel: "ECPU3") == .efficiency)
        #expect(IOReportProbe.kind(ofCoreChannel: "PCPU0") == .performance)
        #expect(IOReportProbe.kind(ofCoreChannel: "GPUPH") == nil)
    }
}

struct ChipAndGPUTests {
    @Test func topologyText() {
        let levels = [ChipInfoProbe.PerfLevel(name: "Performance", physicalCPUs: 4, l2Bytes: 16_777_216),
                      ChipInfoProbe.PerfLevel(name: "Efficiency", physicalCPUs: 6, l2Bytes: 4_194_304)]
        #expect(ChipInfoProbe.topologyText(levels) == "4 Performance (16 MB L2) + 6 Efficiency (4 MB L2)")
        #expect(ChipInfoProbe.topologyText([.init(name: "Level 0", physicalCPUs: 8, l2Bytes: nil)]) == "8 Level 0")
        #expect(ChipInfoProbe.topologyText([]) == nil)
    }

    @Test func loadAverageText() {
        #expect(CPULoadProbe.loadAverageText([1.234, 2.346, 3.456]) == "1.23 / 2.35 / 3.46")
    }

    @Test func gpuPerformanceStatistics() {
        // Recorded PerformanceStatistics (subset).
        let stats: [String: Any] = [
            "Device Utilization %": NSNumber(value: 14), "Renderer Utilization %": NSNumber(value: 14),
            "Tiler Utilization %": NSNumber(value: 140), "In use system memory": NSNumber(value: 750_190_592),
            "Alloc system memory": NSNumber(value: 2_865_168_384), "recoveryCount": NSNumber(value: 0),
        ]
        let byID = Dictionary(uniqueKeysWithValues: GPUStatsProbe.read(stats).map { ($0.id, $0.value.number) })
        #expect(byID["gpu.utilization"] == 14)
        #expect(byID["gpu.renderer"] == 14)
        #expect(byID["gpu.tiler"] == 100)   // clamped
        #expect(byID["gpu.memoryInUse"] == 750_190_592)
        #expect(byID["gpu.memoryAllocated"] == 2_865_168_384)
        #expect(GPUStatsProbe.read(nil).isEmpty)
        #expect(GPUStatsProbe.read(["Device Utilization %": "x"]).isEmpty)
    }
}

struct CPUTopTests {
    typealias Key = CPUTopProbe.Key

    @Test func ranksByDeltaAndSkipsReusedPIDs() {
        let names: [pid_t: String] = [10: "swift-frontend", 11: "Safari", 12: "claude", 13: "idle-app", 14: "new"]
        let previous: [Key: UInt64] = [
            Key(pid: 10, start: 1): 1_000, Key(pid: 11, start: 1): 1_000, Key(pid: 12, start: 1): 1_000,
            Key(pid: 13, start: 1): 1_000, Key(pid: 14, start: 1): 0,
        ]
        let current: [Key: UInt64] = [
            Key(pid: 10, start: 1): 1_000 + 24_000_000, Key(pid: 11, start: 1): 1_000 + 6_000_000,
            Key(pid: 12, start: 1): 1_000 + 12_000_000, Key(pid: 13, start: 1): 1_000,
            Key(pid: 14, start: 2): 50_000_000,   // pid reused: different start time, no delta
        ]
        // 24 MHz ticks (41.67 ns each) over 1 s.
        let top = CPUTopProbe.top(previous: previous, current: current, elapsedNanos: 1e9, nanosPerTick: 125.0 / 3,
                                  count: 2) { names[$0] }
        #expect(top.map(\.name) == ["swift-frontend", "claude"])
        #expect(abs(top[0].percent - 100) < 1e-9)
        #expect(abs(top[1].percent - 50) < 1e-9)
        #expect(CPUTopProbe.text(top) == "swift-frontend 100% · claude 50%")
        #expect(CPUTopProbe.text([]) == "No activity")
    }
}

/// Two real reads a second apart, for the rate probes whose smoke-test sample comes too soon after
/// `discover()`. Prints with `QALM_PROBE_DUMP=1`; skipped on CI.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil, "reads this Mac's real counters, outside CI"))
struct ComputeLiveIntervalTests {
    @Test(arguments: [IOReportProbe.id, CPUTopProbe.id, CPULoadProbe.id, CPUClusterProbe.id, MemoryStatsProbe.id])
    func ratesAfterOneSecond(_ id: String) throws {
        let factory = try #require(ProbeRegistry.all.first { $0.id == id })
        let probe = factory.make(SensorOptions())
        let descriptors = probe.discover()
        try #require(!descriptors.isEmpty, "\(id) hidden on this Mac")
        Thread.sleep(forTimeInterval: 1)
        let started = Date()
        let readings = probe.sample()
        let ms = Date().timeIntervalSince(started) * 1000
        #expect(!readings.isEmpty)
        // The budget is the probe's target on an idle Mac; a loaded one runs several times slower,
        // so only a probe far past it (a hang) fails.
        #expect(ms < probe.budget * 1000 * 10, "\(id) took \(ms) ms (budget \(probe.budget * 1000) ms)")
        let byID = Dictionary(descriptors.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for r in readings {
            let d = try #require(byID[r.id])
            #expect(RangeCheck.accepts(r.value, unit: d.unit), "\(r.id) out of range: \(r.value)")
            if ProcessInfo.processInfo.environment["QALM_PROBE_DUMP"] != nil {
                print("[\(id) +1s] \(r.id) = \(HUDFormat.reading(r.value, descriptor: d))")
            }
        }
        if ProcessInfo.processInfo.environment["QALM_PROBE_DUMP"] != nil {
            print("[\(id) +1s] \(readings.count) readings in \(String(format: "%.2f", ms)) ms")
        }
    }
}
