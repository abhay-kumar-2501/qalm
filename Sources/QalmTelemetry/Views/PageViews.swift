import QalmCore
import SwiftUI

private let minimumCardWidth: CGFloat = 188

/// The page body: a hero for pages that have one, then one grid per sub-branch. A page lists only
/// metrics present in the catalogue; with none it says why (spec 7.2).
struct PageView: View {
    @Bindable var model: TelemetryModel

    var body: some View {
        let sections = model.sections
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if model.page == .overview && !model.isFiltering {
                    OverviewView(model: model)
                } else {
                    if !model.isFiltering { PageHero(model: model) }
                    if sections.isEmpty {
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
            max(1, Int((proxy.size.width - 2 * NativeMetrics.padding + 8) / (minimumCardWidth + 8)))
        } action: { model.columns = $0 }
    }

    private func grid(_ section: PageSection) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumCardWidth), spacing: 8, alignment: .top)], spacing: 8) {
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

/// The calm instrument at the top of a data page, when the page has one.
struct PageHero: View {
    var model: TelemetryModel

    var body: some View {
        switch model.page.category {
        case .power?: PowerHero(model: model)
        case .thermal?: ThermalHero(model: model)
        case .compute?: ComputeHero(model: model)
        case .memory?: MemoryHero(model: model)
        case .storage?: StorageHero(model: model)
        case .connectivity?: NetworkHero(model: model)
        case .display?: DisplayInfoCard(model: model)
        case .system?: SpecCardLauncher(model: model)
        default: EmptyView()
        }
    }
}

// MARK: - Overview

/// The Overview (`PFD`): power on the left, the balance in the centre, the battery on the right;
/// four gauges; the status grid and one network trend. It references leaves and adds none.
struct OverviewView: View {
    var model: TelemetryModel

    var body: some View {
        let sampler = model.sampler
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                if let power = sampler.model(for: TelemetryLayout.overviewPower) {
                    OverviewTrendCard(model: power, label: "Power", secondary: sampler.model(for: TelemetryLayout.overviewBalance),
                                      selected: model.selection == power.id) { model.select(power.id) }
                }
                if let balance = sampler.model(for: TelemetryLayout.overviewBalance) {
                    BalanceCard(model: balance, selected: model.selection == balance.id) { model.select(balance.id) }
                }
                if let battery = sampler.model(for: TelemetryLayout.overviewBattery) {
                    MetricCard(model: battery, selected: model.selection == battery.id) { model.select(battery.id) }
                }
            }
            HStack(alignment: .top, spacing: 8) {
                ForEach(TelemetryLayout.overviewGauges, id: \.self) { id in
                    if let metric = sampler.model(for: id) {
                        GaugeCard(model: metric, label: Self.gaugeLabels[id] ?? metric.descriptor.title,
                                  selected: model.selection == id) { model.select(id) }
                    }
                }
            }
            HStack(alignment: .top, spacing: 8) {
                let lamps = model.lamps
                if !lamps.isEmpty {
                    PanelCard(title: "Status") { StatusGrid(lamps: lamps) }
                }
                if let down = sampler.model(for: "network.down") {
                    OverviewTrendCard(model: down, label: "Network", secondary: sampler.model(for: "network.up"),
                                      selected: model.selection == down.id) { model.select(down.id) }
                }
            }
        }
    }

    static let gaugeLabels: [MetricID: String] = [
        "cpu.load.total": "CPU", "gpu.utilization": "GPU", "memory.pressure": "Memory", "thermal.soc.max": "SoC",
    ]
}

/// A readout over a trend line, with an optional dashed second series.
struct OverviewTrendCard: View {
    var model: MetricModel
    var label: String
    var secondary: MetricModel?
    var selected: Bool
    var onSelect: () -> Void

    var body: some View {
        let d = model.descriptor
        CardChrome(selected: selected, spoken: HUDAccessibilityText.phrase(
            label: label, value: model.text, unit: "", state: model.state), onSelect: onSelect) {
            VStack(alignment: .leading, spacing: 8) {
                if case .number(let v)? = model.reading?.value {
                    ValueReadout(v, descriptor: d, label: label, signed: MetricPresentation.isSigned(d), state: model.state)
                } else {
                    ValueReadout(label: label, value: model.text)
                }
                if model.hasTrend {
                    TrendChart(samples: model.samples, secondary: secondary?.samples ?? [], unit: d.unit,
                               fractionDigits: d.fractionDigits, label: "\(label) trend")
                        .frame(height: 64)
                }
            }
        }
    }
}

/// Battery power as a balance: charging to the right, discharging to the left.
struct BalanceCard: View {
    var model: MetricModel
    var selected: Bool
    var onSelect: () -> Void

    var body: some View {
        let d = model.descriptor
        let value = model.reading?.value.number ?? 0
        CardChrome(selected: selected, spoken: HUDAccessibilityText.phrase(
            label: "Battery power", value: HUDFormat.value(value, unit: .none, fractionDigits: d.fractionDigits, signed: true),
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

// MARK: - Page heroes

struct PowerHero: View {
    var model: TelemetryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                if let battery = model.sampler.model(for: "battery.power") {
                    BalanceCard(model: battery, selected: model.selection == battery.id) { model.select(battery.id) }
                }
                PowerFlowCard(model: model)
            }
            ChargeAdvisorCard(model: model)
        }
    }
}

/// Adapter, system load and battery in watts, each on its own line, with adapter loss.
struct PowerFlowCard: View {
    var model: TelemetryModel

    var body: some View {
        let rows: [(String, MetricID)] = [("Adapter in", "power.systemIn"), ("System load", "power.systemLoad"),
                                           ("Battery", "battery.power"), ("Adapter loss", "power.adapterLoss")]
        PanelCard(title: "Power flow") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows, id: \.1) { label, id in
                    if let metric = model.sampler.model(for: id) {
                        HStack {
                            Text(label).font(.body).foregroundStyle(.secondary)
                            Spacer()
                            Text(metric.text).font(.body).monospacedDigit().foregroundStyle(.primary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

struct ThermalHero: View {
    var model: TelemetryModel

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if let soc = model.sampler.model(for: "thermal.soc.max") {
                GaugeCard(model: soc, label: "SoC", selected: model.selection == soc.id) { model.select(soc.id) }
                    .frame(maxWidth: 200)
            }
            PanelCard(title: "Cooling") {
                HStack(spacing: 8) {
                    TagLabel("Passive", tint: .accent)
                    TagLabel("No fan")
                }
                Text("This Mac cools itself without a fan, so heat shows up first as slower clocks under sustained load.")
                    .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct ComputeHero: View {
    var model: TelemetryModel

    var body: some View {
        if let cores = model.sampler.model(for: "cpu.load.perCore"), case .vector(let values)? = cores.reading?.value {
            PanelCard(title: "Cores") {
                VectorBars(values: values, range: 0...100)
                    .frame(height: 72)
                Text("\(values.count) cores, \(Int((values.reduce(0, +) / Double(max(values.count, 1))).rounded()))% on average")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct MemoryHero: View {
    var model: TelemetryModel

    var body: some View {
        // Series colours in their fixed order: accent, indigo, teal, gray; state colours stay for states.
        let parts: [(String, MetricID, Color?)] = [
            ("App", "memory.app", Color.accentColor), ("Wired", "memory.wired", Color.indigo),
            ("Compressed", "memory.compressed", Color.teal), ("Cached", "memory.cached", Color.gray),
            ("Free", "memory.free", nil),
        ]
        let present = parts.compactMap { label, id, color -> SegmentedBar.Part? in
            guard let v = model.sampler.model(for: id)?.reading?.value.number else { return nil }
            return SegmentedBar.Part(id: id.rawValue, label: label, value: v, color: color)
        }
        if !present.isEmpty {
            PanelCard(title: "Where memory goes") { SegmentedBar(parts: present) }
        }
    }
}

struct StorageHero: View {
    var model: TelemetryModel

    var body: some View {
        let total = model.sampler.model(for: "storage.total")?.reading?.value.number
        let free = model.sampler.model(for: "storage.available")?.reading?.value.number
        if let total, let free, total > 0 {
            let used = min(max(1 - free / total, 0), 1)
            PanelCard(title: "Capacity") {
                LevelGauge(level: used, color: used > 0.9 ? .orange : .accentColor, label: "Storage used")
                Text("\(Int((used * 100).rounded()))% used, \(HUDFormat.value(free, unit: .bytes)) free of \(HUDFormat.value(total, unit: .bytes))")
                    .font(.body).foregroundStyle(.secondary)
            }
        }
    }
}

struct NetworkHero: View {
    var model: TelemetryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let down = model.sampler.model(for: "network.down") {
                OverviewTrendCard(model: down, label: "Throughput", secondary: model.sampler.model(for: "network.up"),
                                  selected: model.selection == down.id) { model.select(down.id) }
            }
            NetworkTestCard(model: model.network)
        }
    }
}
