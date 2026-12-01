import Foundation
import QalmCore

/// SMC temperatures and power rails (spec 4.5 "Thermal", `power.smcRails`), class U. One
/// read-only AppleSMC connection; key info is cached and the key list is enumerated once in
/// `discover()`. Key meanings on the M4 are community-inferred, and every descriptor says so.
final class SMCProbe: SensorProbe, @unchecked Sendable {
    static let id = "smc"
    static let isUndocumented = true
    static let title = "SMC temperatures and power rails (AppleSMC)"
    static let metricIDs: [MetricID] = [
        "thermal.pCluster", "thermal.eCluster", "thermal.gpu", "thermal.ambient", "thermal.wifi", "thermal.vrm",
        "thermal.cooling", "power.smcRails",
    ]

    /// Cluster key families: `Tp*` (P-cluster), `Te*` (E-cluster), `Tg0*` (GPU).
    static let familyPrefixes: [(MetricID, String)] = [
        ("thermal.pCluster", "Tp"), ("thermal.eCluster", "Te"), ("thermal.gpu", "Tg0"),
    ]
    /// Power rails shown in `power.smcRails`, with the meaning SENSORS.md could pin down.
    static let rails: [(key: String, label: String)] = [
        ("PSTR", "system"), ("PDTR", "DC in"), ("PPBR", "PPBR"), ("PHPS", "PHPS"), ("PMVC", "PMVC"),
        ("PZC0", "PZC0"), ("PZC1", "PZC1"),
    ]

    private let smc = SMCClient()
    private var familyKeys: [MetricID: [String]] = [:]
    private var vrmKeys: [String] = []
    private var railKeys: [(key: String, label: String)] = []
    private var hasAmbient = false
    private var hasWiFi = false
    private var hasFan = false

    func discover() -> [MetricDescriptor] {
        guard smc.open() else { return [] }
        let keys = smc.allKeys()
        guard !keys.isEmpty else { return [] }
        let floatKeys = Set(keys.filter { $0.hasPrefix("T") || $0.hasPrefix("P") }
            .filter { smc.keyInfo($0)?.type == "flt " })
        for (id, prefix) in Self.familyPrefixes {
            familyKeys[id] = floatKeys.filter { $0.hasPrefix(prefix) }.sorted()
        }
        vrmKeys = ["TVh0", "TVh1", "TVh2"].filter { floatKeys.contains($0) }
        railKeys = Self.rails.filter { floatKeys.contains($0.key) }
        hasAmbient = floatKeys.contains("TAOL")
        hasWiFi = floatKeys.contains("TW0P")
        hasFan = smc.keyInfo("FNum") != nil || smc.keyInfo("F0Ac") != nil

        let inferred = "Key meanings on Apple silicon are community-inferred, not documented by Apple"
        func src(_ keys: String) -> MetricSource { .undocumentedKey("AppleSMC \(keys)") }
        var out: [MetricDescriptor] = []
        let titles: [MetricID: (String, String)] = [
            "thermal.pCluster": ("P-cluster temperature", "PCL°"),
            "thermal.eCluster": ("E-cluster temperature", "ECL°"),
            "thermal.gpu": ("GPU temperature", "GPU°"),
        ]
        for (id, prefix) in Self.familyPrefixes where !(familyKeys[id] ?? []).isEmpty {
            let (title, short) = titles[id]!
            out.append(.leaf(id, title, short: short, unit: .celsius, source: src("\(prefix)* flt"), maxDemand: .live,
                             range: 20...110, warnAbove: 95, criticalAbove: 105, digits: 1, history: true,
                             note: "Mean over the sensors of the cluster, taking the lowest of each set of three keys. \(inferred)"))
        }
        if hasAmbient {
            out.append(.leaf("thermal.ambient", "Airflow / ambient temperature", short: "AMB°", unit: .celsius,
                             source: src("TAOL"), maxDemand: .live, range: 0...60, digits: 1, history: true, note: inferred))
        }
        if hasWiFi {
            out.append(.leaf("thermal.wifi", "Wi-Fi chip temperature", short: "WIF°", unit: .celsius,
                             source: src("TW0P"), maxDemand: .live, range: 20...100, digits: 1, history: true, note: inferred))
        }
        if !vrmKeys.isEmpty {
            out.append(.leaf("thermal.vrm", "Voltage regulator hot spot", short: "VRM°", unit: .celsius,
                             source: src("TVh0-2"), maxDemand: .live, range: 20...110, warnAbove: 95, digits: 1,
                             history: true, note: "Hottest of TVh0-TVh2. \(inferred)"))
        }
        out.append(.leaf("thermal.cooling", "Cooling", short: "COOL", unit: .none,
                         source: .derived("AppleSMC has no fan keys (FNum, F0Ac)"), maxDemand: .event,
                         note: hasFan ? "This Mac has a fan; qalm does not read fan speed" : "Fanless: passive cooling only"))
        if !railKeys.isEmpty {
            out.append(.leaf("power.smcRails", "SMC power rails", short: "RAIL", unit: .none,
                             source: src(railKeys.map(\.key).joined(separator: ", ")), maxDemand: .live,
                             note: "PSTR tracks the battery's SystemLoad and PDTR the adapter input; the other rails are unlabelled. \(inferred)"))
        }
        return out
    }

    func sample() -> [MetricReading] {
        guard smc.open() else { return [] }
        let now = Date()
        var out: [MetricReading] = []
        for (id, _) in Self.familyPrefixes {
            guard let keys = familyKeys[id], !keys.isEmpty else { continue }
            var values: [String: Double] = [:]
            for key in keys {
                if let v = smc.number(key), SMCKeySelection.plausible(v) { values[key] = v }
            }
            if let t = SMCKeySelection.clusterTemperature(values) { out.append(.number(id, t, at: now)) }
        }
        if hasAmbient, let v = smc.number("TAOL"), SMCKeySelection.plausible(v) {
            out.append(.number("thermal.ambient", v, at: now))
        }
        if hasWiFi, let v = smc.number("TW0P"), SMCKeySelection.plausible(v) {
            out.append(.number("thermal.wifi", v, at: now))
        }
        if let v = vrmKeys.compactMap({ smc.number($0) }).filter(SMCKeySelection.plausible).max() {
            out.append(.number("thermal.vrm", v, at: now))
        }
        out.append(.text("thermal.cooling", Self.coolingText(hasFan: hasFan), at: now))
        if !railKeys.isEmpty {
            let values = railKeys.compactMap { rail in smc.number(rail.key).map { (rail.label, $0) } }
            if let text = Self.railsText(values) { out.append(.text("power.smcRails", text, at: now)) }
        }
        return out
    }

    static func coolingText(hasFan: Bool) -> String { hasFan ? "FAN" : "PASSIVE · NO FAN" }

    /// "system 6.16 W · DC in 28.60 W · PPBR 1.15 W". Values outside 0…200 W are dropped.
    static func railsText(_ values: [(String, Double)]) -> String? {
        let parts = values.filter { $0.1.isFinite && $0.1 >= 0 && $0.1 <= 200 }
            .map { String(format: "%@ %.2f W", $0.0, $0.1) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
