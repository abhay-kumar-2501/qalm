import AppKit
import Foundation
import QalmCore
import SwiftUI
@testable import QalmTelemetry

/// A plausible MacBook Air M4 for the kit's render tests and snapshots: descriptors with the real
/// titles, units, ranges and thresholds, ten minutes of history, and trails for the vectors.
@MainActor enum KitFixtures {
    struct Spec {
        var id: MetricID
        var title: String
        var unit: MetricUnit = .none
        var digits: Int = 0
        var range: ClosedRange<Double>? = nil
        var warnAbove: Double? = nil, criticalAbove: Double? = nil, warnBelow: Double? = nil, criticalBelow: Double? = nil
        var history: Bool = false
        var maxDemand: SampleDemand = .live
        var source: MetricSource = .publicAPI("Fixture")
    }

    static let mhz = MetricUnit.custom("MHz")
    static let mv = MetricUnit.custom("mV")

    static let specs: [Spec] = [
        // Power
        Spec(id: "battery.percent", title: "Battery charge", unit: .percent, range: 0...100, warnBelow: 20, criticalBelow: 10, history: true, maxDemand: .event),
        Spec(id: "battery.isCharging", title: "Charging", maxDemand: .event),
        Spec(id: "battery.timeRemaining", title: "Time remaining", unit: .seconds, maxDemand: .event),
        Spec(id: "power.source", title: "Power source", maxDemand: .event),
        Spec(id: "battery.health", title: "Battery health", unit: .percent, digits: 0, range: 0...100, warnBelow: 80),
        Spec(id: "battery.cycles", title: "Cycle count", unit: .count),
        Spec(id: "battery.designCycles", title: "Design cycle count", unit: .count),
        Spec(id: "battery.designCapacity", title: "Design capacity", unit: .milliampereHours),
        Spec(id: "battery.maxCapacity", title: "Full-charge capacity", unit: .milliampereHours),
        Spec(id: "battery.rawCharge", title: "Charge (raw)", unit: .milliampereHours),
        Spec(id: "battery.dailySoc", title: "Today's charge range"),
        Spec(id: "battery.voltage", title: "Battery voltage", unit: .volts, digits: 2, history: true),
        Spec(id: "battery.amperage", title: "Battery current", unit: .milliamperes, history: true),
        Spec(id: "battery.cellVoltages", title: "Cell voltages", unit: .volts, digits: 3),
        Spec(id: "battery.cellImbalance", title: "Cell imbalance", unit: mv, warnAbove: 50, criticalAbove: 100, history: true),
        Spec(id: "battery.power", title: "Battery power", unit: .watts, digits: 1, history: true,
             source: .derived("Voltage × InstantAmperage")),
        Spec(id: "power.systemIn", title: "Power from adapter", unit: .watts, digits: 1, history: true),
        Spec(id: "power.systemLoad", title: "System power", unit: .watts, digits: 1, history: true),
        Spec(id: "power.adapterLoss", title: "Adapter loss", unit: .watts, digits: 2, history: true),
        Spec(id: "power.adapter.name", title: "Adapter", maxDemand: .event),
        Spec(id: "power.adapter.watts", title: "Adapter rating", unit: .watts, maxDemand: .event),
        Spec(id: "power.adapter.contract", title: "Adapter contract", maxDemand: .event),
        Spec(id: "battery.notChargingReason", title: "Why not charging"),
        Spec(id: "power.lowPowerMode", title: "Low Power Mode"),
        Spec(id: "battery.gauge", title: "Gas gauge"),
        // Compute
        Spec(id: "cpu.load.total", title: "CPU load", unit: .percent, range: 0...100, history: true, maxDemand: .fast),
        Spec(id: "cpu.load.user", title: "CPU user", unit: .percent, range: 0...100, history: true, maxDemand: .fast),
        Spec(id: "cpu.load.system", title: "CPU system", unit: .percent, range: 0...100, history: true, maxDemand: .fast),
        Spec(id: "cpu.load.perCore", title: "Per-core load", unit: .percent, range: 0...100, maxDemand: .fast),
        Spec(id: "cpu.load.pCluster", title: "P-cluster load", unit: .percent, range: 0...100, history: true, maxDemand: .fast),
        Spec(id: "cpu.load.eCluster", title: "E-cluster load", unit: .percent, range: 0...100, history: true, maxDemand: .fast),
        Spec(id: "cpu.coreMap", title: "Core map", maxDemand: .event),
        Spec(id: "cpu.dvfsTables", title: "DVFS tables"),
        Spec(id: "cpu.frequency.p", title: "P-cluster frequency", unit: mhz, range: 0...4464, history: true),
        Spec(id: "cpu.frequency.e", title: "E-cluster frequency", unit: mhz, range: 0...2892, history: true),
        Spec(id: "gpu.frequency", title: "GPU frequency", unit: mhz, range: 0...1578, history: true),
        Spec(id: "cpu.power", title: "CPU power", unit: .watts, digits: 2, range: 0...30, history: true),
        Spec(id: "cpu.power.p", title: "P-cluster power", unit: .watts, digits: 2, range: 0...25, history: true),
        Spec(id: "cpu.power.e", title: "E-cluster power", unit: .watts, digits: 2, range: 0...10, history: true),
        Spec(id: "gpu.power", title: "GPU power", unit: .watts, digits: 2, range: 0...25, history: true),
        Spec(id: "soc.power.dram", title: "DRAM power", unit: .watts, digits: 2, range: 0...10, history: true),
        Spec(id: "soc.power.display", title: "Display engine power", unit: .watts, digits: 2, range: 0...10, history: true),
        Spec(id: "soc.power.ane", title: "Neural Engine power", unit: .watts, digits: 2, range: 0...10, history: true),
        Spec(id: "soc.power.other", title: "Other SoC power", unit: .watts, digits: 2, range: 0...10, history: true),
        Spec(id: "gpu.utilization", title: "GPU utilization", unit: .percent, range: 0...100, history: true, maxDemand: .fast),
        Spec(id: "gpu.renderer", title: "GPU renderer", unit: .percent, range: 0...100, history: true, maxDemand: .fast),
        Spec(id: "gpu.tiler", title: "GPU tiler", unit: .percent, range: 0...100, history: true, maxDemand: .fast),
        Spec(id: "gpu.cores", title: "GPU cores", unit: .count),
        Spec(id: "gpu.memoryInUse", title: "GPU memory in use", unit: .bytes, history: true),
        Spec(id: "cpu.loadAverage", title: "Load average"),
        Spec(id: "cpu.topology", title: "Core types"),
        Spec(id: "gpu.name", title: "GPU"),
        Spec(id: "cpu.top", title: "Top processes"),
        // Memory
        Spec(id: "memory.pressure", title: "Memory pressure", unit: .percent, range: 0...100, warnAbove: 70, criticalAbove: 90, history: true),
        Spec(id: "memory.pressureLevel", title: "Memory pressure level"),
        Spec(id: "memory.total", title: "Installed memory", unit: .bytes),
        Spec(id: "memory.used", title: "Memory used", unit: .bytes, digits: 1, range: 0...16e9, history: true),
        Spec(id: "memory.app", title: "App memory", unit: .bytes, range: 0...16e9, history: true),
        Spec(id: "memory.wired", title: "Wired memory", unit: .bytes, range: 0...16e9),
        Spec(id: "memory.compressed", title: "Compressed", unit: .bytes, range: 0...16e9, history: true),
        Spec(id: "memory.cached", title: "Cached files", unit: .bytes, range: 0...16e9),
        Spec(id: "memory.free", title: "Free memory", unit: .bytes, range: 0...16e9),
        Spec(id: "memory.swapUsed", title: "Swap used", unit: .bytes, history: true),
        Spec(id: "memory.swapTotal", title: "Swap size", unit: .bytes),
        // Thermal
        Spec(id: "thermal.soc.max", title: "SoC temperature (hottest)", unit: .celsius, digits: 1, range: 20...110, warnAbove: 95, criticalAbove: 105, history: true),
        Spec(id: "thermal.soc.avg", title: "SoC temperature (average)", unit: .celsius, digits: 1, range: 20...110, history: true),
        Spec(id: "thermal.soc.sensors", title: "SoC die sensors", unit: .celsius, digits: 1, range: 20...110),
        Spec(id: "thermal.pCluster", title: "P-cluster temperature", unit: .celsius, digits: 1, range: 20...110, warnAbove: 95, criticalAbove: 105, history: true),
        Spec(id: "thermal.eCluster", title: "E-cluster temperature", unit: .celsius, digits: 1, range: 20...110, warnAbove: 95, criticalAbove: 105, history: true),
        Spec(id: "thermal.gpu", title: "GPU temperature", unit: .celsius, digits: 1, range: 20...110, warnAbove: 95, criticalAbove: 105, history: true),
        Spec(id: "thermal.battery", title: "Battery temperature", unit: .celsius, digits: 1, range: 0...60, warnAbove: 40, criticalAbove: 45, history: true),
        Spec(id: "thermal.ssd", title: "SSD temperature", unit: .celsius, digits: 1, range: 20...90, history: true),
        Spec(id: "thermal.ambient", title: "Airflow / ambient temperature", unit: .celsius, digits: 1, range: 0...60, history: true),
        Spec(id: "thermal.wifi", title: "Wi-Fi chip temperature", unit: .celsius, digits: 1, range: 20...100, history: true),
        Spec(id: "thermal.vrm", title: "Voltage regulator hot spot", unit: .celsius, digits: 1, range: 20...110, warnAbove: 95, history: true),
        Spec(id: "thermal.state", title: "Thermal state"),
        Spec(id: "thermal.pressure", title: "Thermal pressure"),
        Spec(id: "thermal.cooling", title: "Cooling"),
        // Network, storage, display, system
        Spec(id: "network.down", title: "Download", unit: .bitsPerSecond, history: true, maxDemand: .fast),
        Spec(id: "network.up", title: "Upload", unit: .bitsPerSecond, history: true, maxDemand: .fast),
        Spec(id: "storage.write", title: "Disk write", unit: .bytesPerSecond, history: true, maxDemand: .fast),
        Spec(id: "storage.read", title: "Disk read", unit: .bytesPerSecond, history: true, maxDemand: .fast),
        Spec(id: "display.brightness", title: "Brightness", unit: .percent, range: 0...100, history: true),
        Spec(id: "system.model", title: "Model"),
        Spec(id: "system.chip", title: "Chip"),
        Spec(id: "system.osVersion", title: "macOS"),
        Spec(id: "system.build", title: "Build"),
        Spec(id: "system.uptime", title: "Uptime", unit: .seconds),
        Spec(id: "network.vpn", title: "VPN"),
        Spec(id: "audio.input.inUse", title: "Microphone in use"),
        Spec(id: "camera.inUse", title: "Camera in use"),
    ]

    static func descriptor(_ s: Spec) -> MetricDescriptor {
        MetricDescriptor(id: s.id, category: MetricTaxonomy.leaf(s.id)?.category ?? .system, title: s.title,
                         shortLabel: String(s.id.rawValue.prefix(4)).uppercased(), unit: s.unit, source: s.source,
                         maxDemand: s.maxDemand, range: s.range, warnAbove: s.warnAbove, criticalAbove: s.criticalAbove,
                         warnBelow: s.warnBelow, criticalBelow: s.criticalBelow, fractionDigits: s.digits,
                         keepsHistory: s.history)
    }

    /// The catalogue, optionally without some metrics (to exercise missing-data paths).
    static func catalog(excluding: Set<MetricID> = []) -> [MetricDescriptor] {
        specs.filter { !excluding.contains($0.id) }.map(descriptor)
    }

    /// A smooth, deterministic wave around `base`.
    static func wave(_ t: Double, base: Double, amplitude: Double, period: Double = 180, phase: Double = 0) -> Double {
        base + amplitude * (0.6 * sin(2 * .pi * t / period + phase) + 0.4 * sin(2 * .pi * t / (period / 3.7) + phase * 2))
    }

    /// Latest values (numbers follow `wave` at t = 600 s for metrics with history).
    static let numbers: [MetricID: (base: Double, amplitude: Double)] = [
        "battery.percent": (82, 0.6), "battery.voltage": (11.58, 0.02), "battery.amperage": (1862, 60),
        "battery.cellImbalance": (4, 1), "battery.power": (21.6, 1.2), "power.systemIn": (28.6, 1.6),
        "power.systemLoad": (7.1, 1.4), "power.adapterLoss": (0.7, 0.05),
        "cpu.load.total": (18, 9), "cpu.load.user": (11, 6), "cpu.load.system": (7, 3), "cpu.load.pCluster": (22, 12),
        "cpu.load.eCluster": (31, 9), "cpu.frequency.p": (2140, 500), "cpu.frequency.e": (1430, 300),
        "gpu.frequency": (720, 200), "cpu.power": (0.81, 0.3), "cpu.power.p": (0.51, 0.25), "cpu.power.e": (0.30, 0.08),
        "gpu.power": (0.17, 0.08), "soc.power.dram": (0.27, 0.05), "soc.power.display": (0.11, 0.01),
        "soc.power.ane": (0.0, 0.0), "soc.power.other": (0.31, 0.04), "gpu.utilization": (9, 6), "gpu.renderer": (7, 5),
        "gpu.tiler": (3, 2), "gpu.memoryInUse": (1.2e9, 1e8),
        "memory.pressure": (46, 4), "memory.used": (11.2e9, 3e8), "memory.app": (6.1e9, 3e8), "memory.compressed": (1.4e9, 2e8),
        "memory.swapUsed": (2.7e9, 1e8),
        "thermal.soc.max": (41.2, 4), "thermal.soc.avg": (36.4, 2.5), "thermal.pCluster": (41.2, 4), "thermal.eCluster": (36.0, 2),
        "thermal.gpu": (33.5, 1.5), "thermal.battery": (31.0, 0.3), "thermal.ssd": (34.0, 0.8), "thermal.ambient": (27.5, 0.5),
        "thermal.wifi": (38.0, 0.7), "thermal.vrm": (44.0, 3),
        "network.down": (340_000 * 8, 250_000 * 8), "network.up": (34_000 * 8, 20_000 * 8),
        "storage.write": (1.2e6, 1e6), "storage.read": (3.4e6, 2e6), "display.brightness": (63, 0),
    ]

    static let fixed: [MetricID: MetricValue] = [
        "battery.isCharging": .flag(true), "battery.timeRemaining": .number(4320), "power.source": .text("AC"),
        "battery.health": .number(98.6), "battery.cycles": .number(88), "battery.designCycles": .number(1000),
        "battery.designCapacity": .number(4629), "battery.maxCapacity": .number(4566), "battery.rawCharge": .number(3762),
        "battery.dailySoc": .text("14–82%"), "battery.cellVoltages": .vector([3.858, 3.861, 3.857]),
        "power.adapter.name": .text("30W USB-C Power Adapter"), "power.adapter.watts": .number(30),
        "power.adapter.contract": .text("20 V / 1.49 A"), "battery.notChargingReason": .text("none"),
        "power.lowPowerMode": .flag(false), "battery.gauge": .text("bq40z651 · ChemID 6273"),
        "cpu.coreMap": .text("E 0–5 · P 6–9"),
        "cpu.dvfsTables": .text("E 900–2892 MHz (8): 900 1080 1260 1530 1800 2100 2484 2892 · P 912–4464 MHz (20): 912 1056 1224 1392 1564 1728 1884 2052 2256 2424 2604 2784 2952 3096 3264 3408 3600 3828 4056 4464 · GPU 338–1578 MHz (6): 338 618 796 924 1250 1578"),
        "gpu.cores": .number(10), "cpu.loadAverage": .text("2.14 1.98 1.87"), "cpu.topology": .text("4 Performance · 6 Efficiency"),
        "gpu.name": .text("Apple M4"),
        "cpu.top": .text("WindowServer 12% · Safari 9% · qalm 3% · Mail 2% · kernel_task 2%"),
        "memory.pressureLevel": .text("Normal"), "memory.total": .number(16e9), "memory.wired": .number(2.3e9),
        "memory.cached": .number(3.9e9), "memory.free": .number(1.7e9), "memory.swapTotal": .number(4.3e9),
        "thermal.state": .text("Nominal"), "thermal.pressure": .text("Nominal"), "thermal.cooling": .text("PASSIVE · NO FAN"),
        "system.model": .text("MacBook Air"), "system.chip": .text("Apple M4"), "system.osVersion": .text("26.5.2"),
        "system.build": .text("25F84"), "system.uptime": .number(274_320), "network.vpn": .flag(false),
        "audio.input.inUse": .flag(false), "camera.inUse": .flag(false),
    ]

    /// Ten core loads at time t (logical order: E 0–5, P 6–9).
    static func cores(_ t: Double) -> [Double] {
        (0..<10).map { i in
            let p = i >= 6
            return min(max(wave(t, base: p ? 18 : 30, amplitude: p ? 22 : 12, period: 140 + Double(i) * 17, phase: Double(i)), 0), 100)
        }
    }

    /// 24 die sensors at time t.
    static func sensors(_ t: Double) -> [Double] {
        (0..<24).map { i in wave(t, base: 29 + Double(i % 7) * 0.5, amplitude: 1.4, period: 200 + Double(i) * 9, phase: Double(i)) }
    }

    /// Fills the hub: history for numbers, latest values for everything.
    static func populate(_ hub: FakeSensorHub, now: Date = Date()) {
        let present = Set(hub.catalog.map(\.id))
        for (id, w) in numbers where present.contains(id) {
            let samples = stride(from: 0.0, through: 598, by: 2).map { t in
                MetricSample(date: now.addingTimeInterval(t - 600), value: wave(t, base: w.base, amplitude: w.amplitude))
            }
            if hub.descriptor(id)?.keepsHistory == true { hub.setHistory(id, samples) }
            hub.publish(id, .number(wave(600, base: w.base, amplitude: w.amplitude)), date: now)
        }
        for (id, value) in fixed where present.contains(id) { hub.publish(id, value, date: now) }
        if present.contains("cpu.load.perCore") { hub.publish("cpu.load.perCore", .vector(cores(600)), date: now) }
        if present.contains("thermal.soc.sensors") { hub.publish("thermal.soc.sensors", .vector(sensors(600)), date: now) }
    }

    /// Ten minutes of vector readings at 2 s, delivered through the subscriptions so the
    /// sampler's trails fill (call after the page with the vector has been shown).
    static func fillTrails(_ hub: FakeSensorHub, now: Date = Date()) {
        let present = Set(hub.catalog.map(\.id))
        for t in stride(from: 2.0, through: 600, by: 2) {
            var batch: [MetricReading] = []
            let date = now.addingTimeInterval(t - 600)
            if present.contains("cpu.load.perCore") { batch.append(MetricReading(id: "cpu.load.perCore", value: .vector(cores(t)), date: date)) }
            if present.contains("thermal.soc.sensors") { batch.append(MetricReading(id: "thermal.soc.sensors", value: .vector(sensors(t)), date: date)) }
            hub.publish(batch)
        }
    }

    /// A dashboard model on a fixture hub, opened.
    static func model(_ h: Harness) -> TelemetryModel {
        let hub = h.hub
        let provider: @MainActor () -> any SensorHubProviding = { hub }
        let model = TelemetryModel(
            sampler: TelemetrySampler(hub: provider),
            network: NetworkTestModel(runner: FakeRunner(.hang), hub: provider, confirm: h.confirm, activities: h.activities),
            advisor: ChargeTracker(hub: provider, settings: h.settings, activities: h.activities, openBatterySettings: {}),
            settings: h.settings, pasteboard: RecordingPasteboard(), displayModes: FakeDisplayModes(),
            spec: { SpecCardData.build(hub: hub) })
        model.open()
        return model
    }

    /// Hosts a view in an offscreen window and draws it at 1x (`scale` 1) or 2x.
    static func draw<V: View>(_ view: V, size: CGSize, dark: Bool, scale: CGFloat = 1) -> NSBitmapImageRep? {
        let root = view.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    /// Distinct colours on a coarse grid: an empty or blank drawing has very few.
    static func distinctColours(_ rep: NSBitmapImageRep) -> Int {
        var seen = Set<UInt32>()
        for y in stride(from: 0, to: rep.pixelsHigh, by: 5) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 5) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                seen.insert(UInt32(c.redComponent * 255) << 16 | UInt32(c.greenComponent * 255) << 8 | UInt32(c.blueComponent * 255))
            }
        }
        return seen.count
    }
}
