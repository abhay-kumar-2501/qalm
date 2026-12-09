import QalmCore
import SwiftUI

/// Tile grid minimum width and gap (spec 2.3).
let minimumCardWidth: CGFloat = 176

/// The page body: hero instruments for pages that have them, then one tile grid per sub-branch
/// with the hero's metrics left out (spec 5). A page lists only metrics present in the
/// catalogue; with none it says why (spec 7.2).
struct PageView: View {
    @Bindable var model: TelemetryModel

    var body: some View {
        let sections = model.sections
        ScrollView {
            VStack(alignment: .leading, spacing: NativeMetrics.spacing) {
                if model.page == .overview && !model.isFiltering {
                    OverviewView(model: model)
                } else {
                    if !model.isFiltering { PageHero(model: model) }
                    if sections.isEmpty && !model.hasData(model.page) || (model.isFiltering && sections.isEmpty) {
                        EmptyPageNote(model: model)
                    }
                    ForEach(sections) { section in
                        SectionHeading(title: section.title)
                        grid(section)
                    }
                }
            }
            .padding(NativeMetrics.padding)
        }
        .onGeometryChange(for: Int.self) { proxy in
            max(1, Int((proxy.size.width - 2 * NativeMetrics.padding + NativeMetrics.spacing) / (minimumCardWidth + NativeMetrics.spacing)))
        } action: { model.columns = $0 }
    }

    private func grid(_ section: PageSection) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumCardWidth), spacing: NativeMetrics.spacing, alignment: .top)],
                  spacing: NativeMetrics.spacing) {
            ForEach(section.descriptors) { descriptor in
                if let metric = model.sampler.model(for: descriptor.id) {
                    MetricCard(model: metric, selected: model.selection == descriptor.id) {
                        model.select(descriptor.id)
                    }
                }
            }
        }
    }
}

/// Shown when a page has no metrics.
struct EmptyPageNote: View {
    var model: TelemetryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.isFiltering {
                Text("No metric matches \"\(model.filter)\".").font(.body).foregroundStyle(.secondary)
            } else if model.catalog.isEmpty {
                Text("Sensors are off, so there is nothing to show.").font(.body).foregroundStyle(.secondary)
                Button("Open Sensor settings") { model.openSensorSettings() }.buttonStyle(.bordered)
            } else {
                Text("Undocumented sensors are off, or this Mac has none for this page.")
                    .font(.body).foregroundStyle(.secondary)
                Button("Open Sensor settings") { model.openSensorSettings() }.buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The hero instruments at the top of a data page (spec 5.2).
struct PageHero: View {
    var model: TelemetryModel

    var body: some View {
        switch model.page.category {
        case .power?: PowerHero(model: model)
        case .thermal?: ThermalHero(model: model)
        case .compute?: ComputeHero(model: model)
        default: SecondaryPageHero(model: model)
        }
    }
}

// MARK: - Power flow data

extension PowerFlowData {
    /// Builds the diagram's data from the models the sampler holds.
    @MainActor static func build(_ reader: HeroReader) -> PowerFlowData? {
        let systemIn = reader.number("power.systemIn"), load = reader.number("power.systemLoad")
        guard reader.metric("power.systemIn") != nil || reader.metric("power.systemLoad") != nil else { return nil }
        let battery = reader.number("battery.power")
        let titles: [MetricID: String] = [
            "cpu.power.p": "P-cores", "cpu.power.e": "E-cores", "gpu.power": "GPU", "soc.power.dram": "Memory",
            "soc.power.display": "Display engine", "soc.power.ane": "Neural Engine", "soc.power.other": "Other SoC",
        ]
        let rails = TelemetryLayout.powerRails.compactMap { id -> PowerFlowGeometry.Rail? in
            guard let m = reader.metric(id), let w = m.reading?.value.number else { return nil }
            return PowerFlowGeometry.Rail(id: id, label: titles[id] ?? m.descriptor.title, watts: w, range: m.descriptor.range ?? 0...10)
        }
        let source = reader.value("power.source")?.text
        let adapterWatts = reader.number("power.adapter.watts")
        let onAC = source.map { $0.uppercased() == "AC" || $0.lowercased().contains("adapter") } ?? ((systemIn ?? 0) > 0.5)
        let charging = reader.flag("battery.isCharging") ?? ((battery ?? 0) > 0.05)
        let percent = reader.number("battery.percent")
        let word: String
        if charging { word = "Charging" }
        else if onAC, (percent ?? 0) >= 99 { word = "Full" }
        else if onAC { word = "Not charging" }
        else { word = "On battery" }
        let history = reader.samples("power.systemIn").map(\.value) + reader.samples("power.systemLoad").map(\.value)
            + reader.samples("battery.power").map(\.value) + [systemIn, load, battery].compactMap { $0 }
        return PowerFlowData(
            readings: .init(systemIn: systemIn, systemLoad: load, battery: battery, rails: rails),
            adapterLoss: reader.number("power.adapterLoss"), adapterWatts: adapterWatts,
            adapterName: reader.value("power.adapter.name")?.text, adapterContract: reader.value("power.adapter.contract")?.text,
            onAC: onAC, batteryPercent: percent, batteryWord: word,
            timeRemaining: reader.number("battery.timeRemaining"),
            batteryState: reader.metric("thermal.battery")?.state ?? .normal,
            ceiling: PowerFlowGeometry.ceiling(history: history, adapterWatts: onAC ? adapterWatts : nil),
            pulse: reader.metric("power.systemLoad")?.reading?.date)
    }
}

/// The power flow in a card, or the balance card when neither power reading exists.
struct PowerFlowCard: View {
    var model: TelemetryModel

    var body: some View {
        let reader = HeroReader(model: model)
        if let data = PowerFlowData.build(reader) {
            PowerFlowDiagram(data: data, selection: model.selection) { model.select($0) }
                .padding(.top, 14)
                .frame(maxWidth: .infinity)
                .nativeCard()
        } else if let balance = model.sampler.model(for: "battery.power") {
            BalanceCard(model: balance, selected: model.selection == balance.id) { model.select(balance.id) }
        }
    }
}

// MARK: - Overview

/// The Overview: the power flow, four complications, then the status grid beside the network
/// trend (spec 5.2). It references leaves and adds none.
struct OverviewView: View {
    var model: TelemetryModel

    var body: some View {
        let reader = HeroReader(model: model)
        VStack(alignment: .leading, spacing: NativeMetrics.spacing) {
            PowerFlowCard(model: model)
            ComplicationRow(model: model)
            HStack(alignment: .top, spacing: NativeMetrics.spacing) {
                status.frame(width: 200)
                network(reader).frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private var status: some View {
        let lamps = model.lamps
        if !lamps.isEmpty {
            PanelCard(title: "Status") {
                VStack(alignment: .leading, spacing: 6) { StatusGrid(lamps: lamps) }
            }
        }
    }

    @ViewBuilder private func network(_ r: HeroReader) -> some View {
        if r.metric("network.down") != nil || r.metric("network.up") != nil {
            HeroPanel("Network") {
                MirrorTrend(first: r.samples("network.down"), second: r.samples("network.up"),
                            unit: r.metric("network.down")?.descriptor.unit ?? .bitsPerSecond,
                            firstReadout: r.mirrorReadout("network.down", label: "Download", symbol: "arrow.down"),
                            secondReadout: r.mirrorReadout("network.up", label: "Upload", symbol: "arrow.up"),
                            minimumCeiling: 1000, selected: model.selection, onSelect: { r.select($0) })
            }
        }
    }
}

/// The four Overview complications: CPU, GPU, memory, thermal (spec 4.2).
struct ComplicationRow: View {
    var model: TelemetryModel

    var body: some View {
        let r = HeroReader(model: model)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: NativeMetrics.spacing)], spacing: NativeMetrics.spacing) {
            if let m = r.metric("cpu.load.total") {
                let map = CoreMapText.parse(r.value("cpu.coreMap")?.text)
                let cores = r.value("cpu.load.perCore")?.vector ?? []
                Complication(reading: reading(m, label: "CPU", secondary: r.number("cpu.frequency.p").map { "P \(DVFSLadderGeometry.label($0))" }),
                             selected: r.selected(m.id), onSelect: { r.select(m.id) }) {
                    CoreColumnsMicro(values: map?.reorder(cores) ?? cores, clusterBreak: map?.clusterBreak)
                }
            }
            if let m = r.metric("gpu.utilization") {
                Complication(reading: reading(m, label: "GPU", secondary: r.formatted("gpu.power")),
                             selected: r.selected(m.id), onSelect: { r.select(m.id) }) {
                    TwinBarsMicro(top: r.number("gpu.renderer"), bottom: r.number("gpu.tiler"))
                }
            }
            if let m = r.metric("memory.pressure") {
                Complication(reading: reading(m, label: "Memory", secondary: r.formatted("memory.swapUsed").map { "Swap \($0)" }),
                             selected: r.selected(m.id), onSelect: { r.select(m.id) }) {
                    CompositionMicro(parts: ["memory.app", "memory.wired", "memory.compressed", "memory.cached", "memory.free"]
                        .map { r.number($0) ?? 0 })
                }
            }
            if let m = r.metric("thermal.soc.max") {
                let cooling = ThermalMapGeometry.coolingTags(r.value("thermal.cooling")?.text).first.map { "\($0) cooling" }
                Complication(reading: reading(m, label: "Thermal", secondary: cooling, range: 20...110),
                             selected: r.selected(m.id), onSelect: { r.select(m.id) }) {
                    if let word = r.value("thermal.pressure")?.text ?? r.value("thermal.state")?.text {
                        TagLabel(word).font(.caption2)
                    }
                }
            }
        }
    }

    private func reading(_ m: MetricModel, label: String, secondary: String?, range: ClosedRange<Double>? = nil) -> ComplicationReading {
        ComplicationReading(label: label, descriptor: m.descriptor, value: m.reading?.value.number, samples: m.samples,
                            range: range, secondary: secondary)
    }
}

/// Battery power as a balance: charging to the right, discharging to the left. The fallback
/// when the power-flow readings do not exist.
struct BalanceCard: View {
    var model: MetricModel
    var selected: Bool
    var onSelect: () -> Void

    var body: some View {
        let d = model.descriptor
        let value = model.reading?.value.number ?? 0
        CardChrome(selected: selected, spoken: HUDAccessibilityText.phrase(
            label: "Battery power", value: TelemetryFormat.value(value, unit: .none, fractionDigits: d.fractionDigits, signed: true),
            unit: HUDAccessibilityText.spokenUnit(d.unit), state: nil) + (value >= 0 ? ", charging" : ", discharging"),
                   onSelect: onSelect) {
            VStack(alignment: .leading, spacing: 10) {
                ValueReadout(label: "Battery power", value: model.reading?.value.number == nil ? "--" : ValueReadout.split(model.text).value,
                           unit: d.unit.symbol, spokenUnit: HUDAccessibilityText.spokenUnit(d.unit))
                BalanceGauge(value: value, halfRange: BalanceGeometry.halfRange(value: value, range: d.range), unit: d.unit,
                             positiveWord: "Charging", negativeWord: "Discharging", fractionDigits: d.fractionDigits)
            }
        }
    }
}

// MARK: - Battery & power

struct PowerHero: View {
    var model: TelemetryModel

    var body: some View {
        let reader = HeroReader(model: model)
        VStack(alignment: .leading, spacing: NativeMetrics.spacing) {
            PowerFlowCard(model: model)
            if reader.hasAny(["battery.cellVoltages", "battery.health", "battery.cycles", "battery.rawCharge", "battery.dailySoc",
                              "battery.voltage", "battery.maxCapacity", "battery.notChargingReason", "battery.chargeLimit"]) {
                BatteryPackView(reader: reader)
            }
            ChargeAdvisorCard(model: model)
        }
    }
}

// MARK: - Thermal

struct ThermalHero: View {
    var model: TelemetryModel

    private static let mapIDs: [MetricID] = ["thermal.soc.max", "thermal.soc.avg", "thermal.vrm", "thermal.ssd", "thermal.wifi",
                                             "thermal.battery", "thermal.ambient"]

    var body: some View {
        let r = HeroReader(model: model)
        let metrics = Dictionary(uniqueKeysWithValues: Self.mapIDs.compactMap { id in r.metric(id).map { (id, $0) } })
        VStack(alignment: .leading, spacing: NativeMetrics.spacing) {
            if !metrics.isEmpty || r.hasAny(["thermal.pressure", "thermal.state", "thermal.cooling"]) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        if !metrics.isEmpty { ThermalMap(metrics: metrics, selection: model.selection) { model.select($0) } }
                        side(r).frame(width: 200)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        if !metrics.isEmpty { ThermalMap(metrics: metrics, selection: model.selection) { model.select($0) } }
                        side(r)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .nativeCard()
            }
            if let m = r.metric("thermal.soc.sensors"), let values = m.reading?.value.vector {
                DieSensorStrip(values: values, range: m.descriptor.range ?? 20...110,
                               trail: model.sampler.trail(for: m.id), selected: r.selected(m.id)) { r.select(m.id) }
            }
        }
    }

    @ViewBuilder private func side(_ r: HeroReader) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if r.metric("thermal.pressure") != nil || r.metric("thermal.state") != nil {
                let id: MetricID = r.metric("thermal.pressure") != nil ? "thermal.pressure" : "thermal.state"
                ThermalPressureLadder(pressure: r.value("thermal.pressure")?.text,
                                      systemState: r.value("thermal.state")?.text, selected: r.selected(id)) { r.select(id) }
            }
            if let m = r.metric("thermal.soc.max"), let v = m.reading?.value.number {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Headroom").font(.subheadline).foregroundStyle(.secondary)
                    ScaleBar(value: v, descriptor: m.descriptor, samples: m.samples, range: 20...110, showsLabels: true,
                             label: "SoC temperature headroom")
                    if let text = ThermalMapGeometry.headroomText(v, limit: m.descriptor.warnAbove) {
                        Text(text).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if let m = r.metric("thermal.cooling") {
                let tags = ThermalMapGeometry.coolingTags(m.reading?.value.text)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Cooling").font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        ForEach(Array(tags.enumerated()), id: \.offset) { i, tag in
                            TagLabel(tag, tint: i == 0 ? .accent : .primary)
                        }
                    }
                }
                .heroSelectable(r.selected(m.id), spoken: "Cooling, \(tags.joined(separator: ", "))") { r.select(m.id) }
            }
        }
    }
}

// MARK: - CPU & GPU

struct ComputeHero: View {
    var model: TelemetryModel

    var body: some View {
        let r = HeroReader(model: model)
        let map = CoreMapText.parse(r.value("cpu.coreMap")?.text)
        let tables = DVFSTableText.parse(r.value("cpu.dvfsTables")?.text)
        VStack(alignment: .leading, spacing: NativeMetrics.spacing) {
            if let cores = r.metric("cpu.load.perCore"), let trail = model.sampler.trail(for: cores.id) {
                let rows = HeatmapRows.make(map: map, count: max(trail.rows, cores.reading?.value.vector?.count ?? 0))
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        heatmap(trail: trail, rows: rows, r: r).frame(minWidth: 300)
                        Self.dieMap(r, model: model)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        heatmap(trail: trail, rows: rows, r: r)
                        Self.dieMap(r, model: model)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .nativeCard()
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 2 * minimumCardWidth), spacing: NativeMetrics.spacing)],
                      spacing: NativeMetrics.spacing) {
                if r.metric("cpu.load.pCluster") != nil || r.metric("cpu.frequency.p") != nil {
                    cluster("Performance cores", load: "cpu.load.pCluster", frequency: "cpu.frequency.p", power: "cpu.power.p",
                            temperature: "thermal.pCluster", table: tables?.performance, r: r)
                }
                if r.metric("cpu.load.eCluster") != nil || r.metric("cpu.frequency.e") != nil {
                    cluster("Efficiency cores", load: "cpu.load.eCluster", frequency: "cpu.frequency.e", power: "cpu.power.e",
                            temperature: "thermal.eCluster", table: tables?.efficiency, r: r)
                }
                if r.metric("gpu.utilization") != nil || r.metric("gpu.frequency") != nil {
                    cluster("GPU", load: "gpu.utilization", frequency: "gpu.frequency", power: "gpu.power",
                            temperature: "thermal.gpu", table: tables?.gpu, r: r)
                }
            }
            EventListPanel(reader: r, id: "cpu.top", title: "Top processes")
        }
    }

    private func heatmap(trail: VectorTrail, rows: HeatmapRows, r: HeroReader) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Cores").font(.headline)
            CoreHeatmap(trail: trail, rows: rows, selected: r.selected("cpu.load.perCore")) { r.select("cpu.load.perCore") }
        }
    }

    @ViewBuilder static func dieMap(_ r: HeroReader, model: TelemetryModel) -> some View {
        if let map = CoreMapText.parse(r.value("cpu.coreMap")?.text) { dieMap(r, model: model, map: map) }
    }

    private static func dieMap(_ r: HeroReader, model: TelemetryModel, map: CoreMapText) -> some View {
        let cores = r.value("cpu.load.perCore")?.vector ?? []
        func load(_ cpus: [Int]) -> [Double] {
            cpus.map { cores.indices.contains($0) ? IntensityRamp.fraction(cores[$0], in: 0...100) : 0 }
        }
        func powerFraction(_ id: MetricID) -> [Double] {
            guard let m = r.metric(id), let v = m.reading?.value.number else { return [0] }
            return [IntensityRamp.fraction(v, in: m.descriptor.range ?? 0...10)]
        }
        let gpuCount = max(Int(r.number("gpu.cores") ?? 0), 1)
        let gpuLoad = IntensityRamp.fraction(r.number("gpu.utilization") ?? 0, in: 0...100)
        var blocks: [DieMap.Block] = []
        if !map.performance.isEmpty {
            blocks.append(.init(id: "p", title: "Performance", frame: DieMapGeometry.performance, cells: load(map.performance),
                                cellRows: map.performance.count > 2 ? 2 : 1, temperature: r.metric("thermal.pCluster"),
                                target: r.metric("thermal.pCluster") != nil ? "thermal.pCluster" : "cpu.load.perCore"))
        }
        if !map.efficiency.isEmpty {
            blocks.append(.init(id: "e", title: "Efficiency", frame: DieMapGeometry.efficiency, cells: load(map.efficiency),
                                cellRows: map.efficiency.count > 2 ? 2 : 1, temperature: r.metric("thermal.eCluster"),
                                target: r.metric("thermal.eCluster") != nil ? "thermal.eCluster" : "cpu.load.perCore"))
        }
        blocks.append(.init(id: "gpu", title: "GPU", frame: DieMapGeometry.gpu, cells: Array(repeating: gpuLoad, count: gpuCount),
                            cellRows: gpuCount > 1 ? 2 : 1, temperature: r.metric("thermal.gpu"),
                            target: r.metric("thermal.gpu") != nil ? "thermal.gpu" : "gpu.utilization"))
        blocks.append(.init(id: "ane", title: "Neural", frame: DieMapGeometry.neural, cells: powerFraction("soc.power.ane"),
                            cellRows: 1, power: r.metric("soc.power.ane"), target: r.metric("soc.power.ane")?.id))
        blocks.append(.init(id: "disp", title: "Display", frame: DieMapGeometry.display, cells: powerFraction("soc.power.display"),
                            cellRows: 1, power: r.metric("soc.power.display"), target: r.metric("soc.power.display")?.id))
        blocks.append(.init(id: "dram", title: "DRAM", frame: DieMapGeometry.dram, cells: powerFraction("soc.power.dram"),
                            cellRows: 1, power: r.metric("soc.power.dram"), target: r.metric("soc.power.dram")?.id))
        return DieMap(chip: r.value("system.chip")?.text, blocks: blocks, selection: model.selection) { model.select($0) }
    }

    private func cluster(_ title: String, load: MetricID, frequency: MetricID, power: MetricID, temperature: MetricID,
                         table: [Double]?, r: HeroReader) -> some View {
        ClusterCard(title: title, load: r.metric(load), frequency: r.metric(frequency), power: r.metric(power),
                    temperature: r.metric(temperature), table: table ?? [], selection: model.selection) { model.select($0) }
    }
}
