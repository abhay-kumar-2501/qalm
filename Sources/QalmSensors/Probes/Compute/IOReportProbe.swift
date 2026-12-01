import Darwin
import Foundation
import QalmCore

/// CPU, GPU and SoC power and the cluster frequencies from the private libIOReport (spec 4.5
/// "CPU" and "GPU and other SoC rails", class X; frequencies also use the U-class DVFS tables).
///
/// One subscription (Energy Model + CPU Stats/CPU Core Performance States + GPU Stats/GPU
/// Performance States) is created in `discover()`, which also takes the baseline sample, so the
/// first `sample()` already has a delta. Each sample keeps the new raw sample as the next baseline.
/// Ownership: `CopyChannelsInGroup`, `CreateSubscription` (and its out-parameter),
/// `CreateSamples` and `CreateSamplesDelta` return +1 references (taken retained, or released in
/// `deinit` for the subscription); the `ChannelGet*` and `StateGetNameForIndex` getters return +0
/// (taken unretained).
final class IOReportProbe: SensorProbe, @unchecked Sendable {
    static let id = "soc.ioreport"
    static let isUndocumented = true
    static let usesPrivateFramework = true
    static let title = "CPU, GPU and SoC power and frequency (IOReport)"
    static let metricIDs: [MetricID] = [
        "cpu.frequency.p", "cpu.frequency.e", "cpu.power", "cpu.power.p", "cpu.power.e",
        "gpu.frequency", "gpu.power", "soc.power.dram", "soc.power.display", "soc.power.ane", "soc.power.other",
    ]

    // MARK: Pure model

    struct State: Equatable, Sendable {
        var name: String
        var residency: Int64
    }

    /// One delta sample reduced to what the leaves need.
    struct Parsed: Equatable, Sendable {
        /// Energy Model channel name → joules over the interval (already unit-scaled).
        var energy: [String: Double] = [:]
        /// CPU Core Performance States channel name ("ECPU0", "PCPU3") → states in index order.
        var cpuCores: [String: [State]] = [:]
        /// GPU Performance States "GPUPH" states in index order.
        var gpu: [State]?
    }

    /// Joules from one Energy Model value and its unit label; nil for an unknown unit.
    static func joules(_ value: Int64, unit: String) -> Double? {
        let scale: Double
        switch unit.trimmingCharacters(in: .whitespaces) {
        case "nJ": scale = 1e-9
        case "uJ", "µJ", "μJ": scale = 1e-6
        case "mJ": scale = 1e-3
        case "J": scale = 1
        default: return nil
        }
        return Double(value) * scale
    }

    /// SoC rails summed into `soc.power.other` (everything that is not CPU, GPU, DRAM, display or ANE).
    static let otherRails: Set<String> = ["AMCC", "DCS", "ISP", "AVE", "VDEC", "VENC", "PRORES", "JPG", "MSR", "SOC_AON", "SOC_REST"]

    static func isOtherRail(_ name: String) -> Bool {
        otherRails.contains(name) || name.contains("PCIe") || name.hasPrefix("apciec")
    }

    /// Watts per leaf. CPU total is the "CPU Energy" channel (it equals ECPU + PCPU on this Mac),
    /// GPU is "GPU Energy" (nJ; the one powermetrics reports), display is DISP + DISPEXT.
    static func powers(_ energy: [String: Double], seconds dt: Double) -> [MetricID: Double] {
        guard dt > 0 else { return [:] }
        var out: [MetricID: Double] = [:]
        func set(_ id: MetricID, _ joules: Double?) {
            if let joules, joules >= 0 { out[id] = joules / dt }
        }
        let e = energy["ECPU"], p = energy["PCPU"]
        set("cpu.power", energy["CPU Energy"] ?? ((e != nil || p != nil) ? (e ?? 0) + (p ?? 0) : nil))
        set("cpu.power.e", e)
        set("cpu.power.p", p)
        set("gpu.power", energy["GPU Energy"] ?? energy["GPU"])
        set("soc.power.dram", energy["DRAM"])
        let display = ["DISP", "DISPEXT"].compactMap { energy[$0] }
        set("soc.power.display", display.isEmpty ? nil : display.reduce(0, +))
        set("soc.power.ane", energy["ANE"])
        let other = energy.filter { isOtherRail($0.key) }.map(\.value)
        set("soc.power.other", other.isEmpty ? nil : other.reduce(0, +))
        return out
    }

    enum CoreKind { case efficiency, performance }

    static func kind(ofCoreChannel name: String) -> CoreKind? {
        if name.hasPrefix("ECPU") { return .efficiency }
        if name.hasPrefix("PCPU") { return .performance }
        return nil
    }

    /// MHz per leaf: each core's residency-weighted average over non-idle states, then the mean
    /// over the cores of the cluster that ran. A cluster that stayed idle gives no value.
    static func frequencies(_ parsed: Parsed, tables: DVFSTable.Tables) -> [MetricID: Double] {
        var out: [MetricID: Double] = [:]
        var e: [Double?] = [], p: [Double?] = []
        for (name, states) in parsed.cpuCores {
            switch kind(ofCoreChannel: name) {
            case .efficiency:
                if let table = tables.efficiency { e.append(DVFSTable.averageMHz(states: states.map { ($0.name, $0.residency) }, table: table)) }
            case .performance:
                if let table = tables.performance { p.append(DVFSTable.averageMHz(states: states.map { ($0.name, $0.residency) }, table: table)) }
            case nil: break
            }
        }
        if let v = DVFSTable.clusterMHz(e) { out["cpu.frequency.e"] = v }
        if let v = DVFSTable.clusterMHz(p) { out["cpu.frequency.p"] = v }
        if let gpu = parsed.gpu, let table = tables.gpu,
           let v = DVFSTable.averageMHz(states: gpu.map { ($0.name, $0.residency) }, table: table) {
            out["gpu.frequency"] = v
        }
        return out
    }

    /// True when the non-idle state count of `states` maps onto `table` (raw or de-duplicated).
    static func tableMatches(_ states: [State], _ table: [Double]?) -> Bool {
        guard let table else { return false }
        let active = states.filter { !DVFSTable.isIdleState($0.name) }.count
        return active > 0 && (active == table.count || active == DVFSTable.deduplicated(table).count)
    }

    // MARK: libIOReport

    typealias CopyChannelsInGroup = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
    typealias MergeChannels = @convention(c) (CFMutableDictionary, CFMutableDictionary, CFTypeRef?) -> Void
    typealias CreateSubscription = @convention(c) (UnsafeRawPointer?, CFMutableDictionary,
                                                   UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> OpaquePointer?
    typealias CreateSamples = @convention(c) (OpaquePointer, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias CreateSamplesDelta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias ChannelGetString = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    typealias SimpleGetIntegerValue = @convention(c) (CFDictionary, Int32) -> Int64
    typealias StateGetCount = @convention(c) (CFDictionary) -> Int32
    typealias StateGetNameForIndex = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
    typealias StateGetResidency = @convention(c) (CFDictionary, Int32) -> Int64
    typealias ChannelGetFormat = @convention(c) (CFDictionary) -> UInt8

    private struct API {
        let copyChannels: CopyChannelsInGroup
        let merge: MergeChannels
        let subscribe: CreateSubscription
        let samples: CreateSamples
        let delta: CreateSamplesDelta
        let group: ChannelGetString
        let subGroup: ChannelGetString
        let name: ChannelGetString
        let unit: ChannelGetString
        let integer: SimpleGetIntegerValue
        let stateCount: StateGetCount
        let stateName: StateGetNameForIndex
        let residency: StateGetResidency
        let format: ChannelGetFormat

        static func load() -> API? {
            func sym<T>(_ name: String, _ type: T.Type) -> T? {
                PrivateSymbol.load(framework: PrivateSymbol.ioReport, symbol: name, as: type)
            }
            guard let copyChannels = sym("IOReportCopyChannelsInGroup", CopyChannelsInGroup.self),
                  let merge = sym("IOReportMergeChannels", MergeChannels.self),
                  let subscribe = sym("IOReportCreateSubscription", CreateSubscription.self),
                  let samples = sym("IOReportCreateSamples", CreateSamples.self),
                  let delta = sym("IOReportCreateSamplesDelta", CreateSamplesDelta.self),
                  let group = sym("IOReportChannelGetGroup", ChannelGetString.self),
                  let subGroup = sym("IOReportChannelGetSubGroup", ChannelGetString.self),
                  let name = sym("IOReportChannelGetChannelName", ChannelGetString.self),
                  let unit = sym("IOReportChannelGetUnitLabel", ChannelGetString.self),
                  let integer = sym("IOReportSimpleGetIntegerValue", SimpleGetIntegerValue.self),
                  let stateCount = sym("IOReportStateGetCount", StateGetCount.self),
                  let stateName = sym("IOReportStateGetNameForIndex", StateGetNameForIndex.self),
                  let residency = sym("IOReportStateGetResidency", StateGetResidency.self),
                  let format = sym("IOReportChannelGetFormat", ChannelGetFormat.self) else { return nil }
            return API(copyChannels: copyChannels, merge: merge, subscribe: subscribe, samples: samples, delta: delta,
                       group: group, subGroup: subGroup, name: name, unit: unit, integer: integer,
                       stateCount: stateCount, stateName: stateName, residency: residency, format: format)
        }
    }

    static let energyGroup = "Energy Model"
    static let cpuStatsGroup = "CPU Stats", cpuStatesSubGroup = "CPU Core Performance States"
    static let gpuStatsGroup = "GPU Stats", gpuStatesSubGroup = "GPU Performance States"
    static let gpuChannel = "GPUPH"
    /// Shorter intervals make energy quantisation noise dominate the watts.
    static let minimumPowerInterval: TimeInterval = 0.05

    private var api: API?
    private var subscription: OpaquePointer?
    private var subscribed: CFMutableDictionary?
    private var previous: CFDictionary?
    private var previousTime: UInt64 = 0
    private var tables = DVFSTable.Tables()
    private var shipped: Set<MetricID> = []

    deinit {
        // The subscription is a CF object ("IOReportSubscription") returned at +1.
        if let subscription { Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(subscription)).release() }
    }

    func discover() -> [MetricDescriptor] {
        guard let api = API.load() else { return [] }
        self.api = api
        guard let channels = api.copyChannels(Self.energyGroup as CFString, nil, 0, 0, 0)?.takeRetainedValue() else { return [] }
        for (group, subGroup) in [(Self.cpuStatsGroup, Self.cpuStatesSubGroup), (Self.gpuStatsGroup, Self.gpuStatesSubGroup)] {
            if let more = api.copyChannels(group as CFString, subGroup as CFString, 0, 0, 0)?.takeRetainedValue() {
                api.merge(channels, more, nil)
            }
        }
        var out: Unmanaged<CFMutableDictionary>?
        guard let subscription = api.subscribe(nil, channels, &out, 0, nil) else { return [] }
        self.subscription = subscription
        guard let subscribed = out?.takeRetainedValue(),
              let baseline = api.samples(subscription, subscribed, nil)?.takeRetainedValue() else { return [] }
        self.subscribed = subscribed
        previous = baseline
        previousTime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        tables = DVFSTable.read()

        // What this Mac offers, from the absolute baseline sample.
        let parsed = parse(baseline, api: api)
        let watts = Self.powers(parsed.energy.mapValues { _ in 0 }, seconds: 1)
        let cores = parsed.cpuCores
        let eCores = cores.filter { Self.kind(ofCoreChannel: $0.key) == .efficiency }.map(\.value)
        let pCores = cores.filter { Self.kind(ofCoreChannel: $0.key) == .performance }.map(\.value)

        let energySource = MetricSource.privateFramework("libIOReport Energy Model ÷ Δt")
        let freqSource = MetricSource.privateFramework("libIOReport CPU Core Performance States × IORegistry pmgr DVFS table")
        var descriptors: [MetricDescriptor] = []
        if !eCores.isEmpty, eCores.allSatisfy({ Self.tableMatches($0, tables.efficiency) }), let table = tables.efficiency {
            descriptors.append(.leaf("cpu.frequency.e", "E-cluster frequency", short: "EFRQ", unit: .megahertz,
                                     source: freqSource, maxDemand: .live, range: 0...(table.max() ?? 3000), history: true,
                                     note: "Residency-weighted over non-idle states, mean of the cores that ran; no value while the cluster is idle"))
        }
        if !pCores.isEmpty, pCores.allSatisfy({ Self.tableMatches($0, tables.performance) }), let table = tables.performance {
            descriptors.append(.leaf("cpu.frequency.p", "P-cluster frequency", short: "PFRQ", unit: .megahertz,
                                     source: freqSource, maxDemand: .live, range: 0...(table.max() ?? 4500), history: true,
                                     note: "Residency-weighted over non-idle states, mean of the cores that ran; no value while the cluster is idle"))
        }
        if let gpu = parsed.gpu, Self.tableMatches(gpu, tables.gpu), let table = tables.gpu {
            descriptors.append(.leaf("gpu.frequency", "GPU frequency", short: "GFRQ", unit: .megahertz,
                                     source: .privateFramework("libIOReport GPU Performance States × IORegistry sgx perf-states"),
                                     maxDemand: .live, range: 0...(table.max() ?? 1500), history: true,
                                     note: "Residency-weighted over active P-states; no value while the GPU is off"))
        }
        let powerLeaves: [(MetricID, String, String, ClosedRange<Double>, String?)] = [
            ("cpu.power", "CPU power", "CPUW", 0...30, "\"CPU Energy\" channel"),
            ("cpu.power.p", "P-cluster power", "PCPW", 0...25, nil),
            ("cpu.power.e", "E-cluster power", "ECPW", 0...10, nil),
            ("gpu.power", "GPU power", "GPUW", 0...25, "\"GPU Energy\" channel (nJ)"),
            ("soc.power.dram", "DRAM power", "DRAM", 0...10, nil),
            ("soc.power.display", "Display engine power", "DISP", 0...10, "DISP + DISPEXT channels (the display pipeline, not the panel backlight)"),
            ("soc.power.ane", "Neural Engine power", "ANE", 0...10, nil),
            ("soc.power.other", "Other SoC power", "SOCW", 0...10, "AMCC, DCS, ISP, AVE, VDEC, MSR, SOC_AON, SOC_REST and PCIe channels"),
        ]
        for (id, title, short, range, note) in powerLeaves where watts[id] != nil {
            descriptors.append(.leaf(id, title, short: short, unit: .watts, source: energySource, maxDemand: .live,
                                     range: range, digits: 2, history: true, note: note))
        }
        shipped = Set(descriptors.map(\.id))
        return descriptors
    }

    func sample() -> [MetricReading] {
        guard let api, let subscription, let subscribed,
              let current = api.samples(subscription, subscribed, nil)?.takeRetainedValue() else { return [] }
        let nowTicks = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let dt = Double(nowTicks &- previousTime) / 1e9
        guard let baseline = previous else {
            previous = current
            previousTime = nowTicks
            return []
        }
        // Too soon after the last read for watts: report frequencies only and keep the baseline,
        // so the next read covers a full interval.
        let longEnough = dt >= Self.minimumPowerInterval
        if longEnough {
            previous = current
            previousTime = nowTicks
        }
        guard let delta = api.delta(baseline, current, nil)?.takeRetainedValue() else { return [] }
        let parsed = parse(delta, api: api)
        var values = Self.frequencies(parsed, tables: tables)
        if longEnough {
            values.merge(Self.powers(parsed.energy, seconds: dt)) { a, _ in a }
        }
        let now = Date()
        return values.filter { shipped.contains($0.key) }.sorted { $0.key < $1.key }.map { .number($0.key, $0.value, at: now) }
    }

    /// Walks the channels of one sample (absolute or delta).
    private func parse(_ sample: CFDictionary, api: API) -> Parsed {
        var parsed = Parsed()
        guard let channels = (sample as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { return parsed }
        for item in channels {
            let channel = item as CFDictionary
            let group = api.group(channel)?.takeUnretainedValue() as String? ?? ""
            let name = api.name(channel)?.takeUnretainedValue() as String? ?? ""
            if group == Self.energyGroup {
                let unit = api.unit(channel)?.takeUnretainedValue() as String? ?? ""
                if let j = Self.joules(api.integer(channel, 0), unit: unit) { parsed.energy[name] = j }
                continue
            }
            guard api.format(channel) == 2 else { continue }
            let subGroup = api.subGroup(channel)?.takeUnretainedValue() as String? ?? ""
            let isCPU = group == Self.cpuStatsGroup && subGroup == Self.cpuStatesSubGroup && Self.kind(ofCoreChannel: name) != nil
            let isGPU = group == Self.gpuStatsGroup && subGroup == Self.gpuStatesSubGroup && name == Self.gpuChannel
            guard isCPU || isGPU else { continue }
            let count = max(0, api.stateCount(channel))
            let states = (0..<count).map { i in
                State(name: api.stateName(channel, i)?.takeUnretainedValue() as String? ?? "",
                      residency: api.residency(channel, i))
            }
            if isCPU { parsed.cpuCores[name] = states } else { parsed.gpu = states }
        }
        return parsed
    }
}
