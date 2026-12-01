import Foundation
import QalmCore
import Testing
@testable import QalmIsland

@MainActor @Suite struct ReadoutCellLayoutTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// A hub with every metric the styles draw, at the given scalar values.
    func hub(_ values: [String: Double], cores: [Double]? = nil, coreMap: String? = "E 0–5 · P 6–9",
             history: Bool = true) -> FakeSensorHub {
        let hub = FakeSensorHub(catalog: cellCatalog())
        for (id, value) in values {
            let metric = MetricID(id)
            if history {
                // Two minutes of samples that end at the value.
                hub.setHistory(metric, (0..<24).map { MetricSample(date: now.addingTimeInterval(Double($0 - 23) * 5),
                                                                   value: value * (0.5 + Double($0) / 46)) })
            }
            hub.publish([MetricReading(id: metric, value: .number(value), date: now)])
        }
        if let cores { hub.publish([MetricReading(id: "cpu.load.perCore", value: .vector(cores), date: now)]) }
        if let coreMap { hub.publish([MetricReading(id: "cpu.coreMap", value: .text(coreMap), date: now)]) }
        return hub
    }

    /// One field per style that suits it.
    let fieldsByStyle: [(ReadoutCellStyle, ReadoutPin)] = [
        (.value, ReadoutPin(metric: "power.systemLoad", format: .glyph)),
        (.ring, ReadoutPin(metric: "battery.percent")),
        (.bar, ReadoutPin(metric: "cpu.load.total")),
        (.trend, ReadoutPin(metric: "thermal.soc.max")),
        (.cores, ReadoutPin(metric: "cpu.load.perCore")),
        (.pair, ReadoutPin(metric: "network.down")),
    ]

    let ranges: [[String: Double]] = [
        ["power.systemLoad": 0, "battery.percent": 0, "cpu.load.total": 0, "thermal.soc.max": 0, "network.down": 0, "network.up": 0],
        ["power.systemLoad": 7.5, "battery.percent": 82, "cpu.load.total": 7, "thermal.soc.max": 41,
         "network.down": 1_200_000, "network.up": 34_000],
        ["power.systemLoad": 99.9, "battery.percent": 100, "cpu.load.total": 100, "thermal.soc.max": 84,
         "network.down": 912_000_000, "network.up": 5],
        ["power.systemLoad": 21.6, "battery.percent": 35, "cpu.load.total": 55, "thermal.soc.max": 60,
         "network.down": 999_999, "network.up": 1_000],
    ]

    // MARK: Fixed widths

    @Test func everyStyleKeepsItsWidthAcrossValueRanges() {
        for (style, field) in fieldsByStyle {
            let styles = [field.metric.rawValue: style.rawValue]
            var widths = Set<Double>()
            for values in ranges {
                let cores = [Double](repeating: values["cpu.load.total"] ?? 0, count: 10)
                let cell = cells(hub: hub(values, cores: cores), fields: [field], styles: styles, now: now)
                #expect(cell.count == 1)
                widths.insert(Double(cell[0].width))
            }
            #expect(widths.count == 1, "\(style) width changed: \(widths)")
        }
    }

    @Test func missingValuesKeepTheWidthOfTextStyles() {
        for (style, field) in fieldsByStyle where style != .cores {
            let styles = [field.metric.rawValue: style.rawValue]
            let present = cells(hub: hub(ranges[1]), fields: [field], styles: styles, now: now)
            let missing = cells(hub: hub([:], cores: nil, coreMap: nil), fields: [field], styles: styles, now: now)
            #expect(present[0].width == missing[0].width, "\(style)")
        }
    }

    @Test func eachStyleDrawsItsKind() {
        let h = hub(ranges[1], cores: [10, 20, 30, 40, 50, 60, 70, 80, 90, 100])
        for (style, field) in fieldsByStyle {
            let cell = cells(hub: h, fields: [field], styles: [field.metric.rawValue: style.rawValue], now: now)[0]
            switch (style, cell.kind) {
            case (.value, .value), (.ring, .ring), (.bar, .bar), (.trend, .trend), (.cores, .cores), (.pair, .pair): break
            default: Issue.record("\(style) drew \(cell.kind)")
            }
        }
    }

    @Test func widthsFollowTheSpecGeometry() {
        let h = hub(ranges[1], cores: [Double](repeating: 50, count: 10))
        func cell(_ metric: MetricID, _ style: ReadoutCellStyle, format: ReadoutPin.Format = .bare) -> ReadoutCellSpec {
            cells(hub: h, fields: [ReadoutPin(metric: metric, format: format)], styles: [metric.rawValue: style.rawValue], now: now)[0]
        }
        let value = cell("battery.percent", .value)
        #expect(value.width == value.textWidth)
        let marked = cell("battery.percent", .value, format: .glyph)
        #expect(marked.width == 12 + 3 + marked.textWidth)
        #expect(marked.mark == .symbol("battery.75percent"))
        let ring = cell("battery.percent", .ring)
        #expect(ring.width == 14 + 3 + ring.textWidth)
        let bar = cell("battery.percent", .bar)
        #expect(bar.width == 4 + 3 + bar.textWidth)
        let trend = cell("thermal.soc.max", .trend)
        #expect(trend.width == 28 + 3 + trend.textWidth)
        let cores = cell("cpu.load.perCore", .cores)
        #expect(Double(cores.width) == 32, "\(Double(cores.width).debugDescription)")
        #expect(cores.text.isEmpty)
    }

    @Test func imageWidthAddsGapsAndPadding() {
        let fields = [ReadoutPin(metric: "power.systemLoad"), ReadoutPin(metric: "battery.percent")]
        let row = cells(hub: hub(ranges[1]), fields: fields, styles: [:], now: now)
        #expect(ReadoutCellLayout.width(of: row) == 2 + row[0].width + 8 + row[1].width + 2)
        #expect(ReadoutCellLayout.width(of: []) == 0)
    }

    @Test func anAlertingCellGainsTheMarkWidth() {
        let field = ReadoutPin(metric: "thermal.soc.max")
        let cool = cells(hub: hub(["thermal.soc.max": 41]), fields: [field], styles: [:], colour: true, now: now)[0]
        let hot = cells(hub: hub(["thermal.soc.max": 90]), fields: [field], styles: [:], colour: true, now: now)[0]
        #expect(!cool.isAlerting)
        #expect(hot.state == .caution)
        #expect(hot.width == cool.width + 15)
        // Colour by state off: no state, no mark.
        let off = cells(hub: hub(["thermal.soc.max": 101]), fields: [field], styles: [:], colour: false, now: now)[0]
        #expect(off.state == .normal)
        #expect(off.width == cool.width)
    }

    // MARK: Ladder mapping

    @Test func compactAndDroppedLevelsFallBackToBareValues() {
        let h = hub(ranges[1], cores: [Double](repeating: 40, count: 10))
        let fields = fieldsByStyle.map(\.1).prefix(4).map { $0 }
        let styles = Dictionary(uniqueKeysWithValues: fieldsByStyle.map { ($0.1.metric.rawValue, $0.0.rawValue) })
        let full = cells(hub: h, fields: fields, styles: styles, compact: false, now: now)
        let compact = cells(hub: h, fields: fields, styles: styles, compact: false, level: .compact, now: now)
        #expect(full.count == 4)
        #expect(compact.count == 4)
        #expect(compact.allSatisfy { $0.kind == .value && $0.mark == .none })
        #expect(compact.allSatisfy { !$0.text.contains(HUDFormat.thinSpace) })
        #expect(ReadoutCellLayout.width(of: compact) < ReadoutCellLayout.width(of: full))
        let dropped = cells(hub: h, fields: fields, styles: styles, level: .dropped(2), now: now)
        #expect(dropped.count == 2)
        #expect(dropped.allSatisfy { $0.kind == .value })
        #expect(cells(hub: h, fields: fields, styles: styles, level: .dropped(9), now: now).count == 1)
    }

    @Test func compactCoresShowTheirMeanAndPairsTheirPrimary() {
        let h = hub(ranges[1], cores: [20, 40, 60, 80])
        let styles = ["cpu.load.perCore": "cores", "network.down": "pair"]
        let fields = [ReadoutPin(metric: "cpu.load.perCore"), ReadoutPin(metric: "network.down")]
        let compact = cells(hub: h, fields: fields, styles: styles, level: .compact, now: now)
        #expect(compact[0].text.hasSuffix("50%"))
        #expect(compact[1].text.hasSuffix("1.20MB/s"))
        #expect(compact[1].kind == .value)
    }

    @Test func glyphAndIslandLevelsDrawNoCells() {
        let h = hub(ranges[1])
        let fields = [ReadoutPin(metric: "battery.percent")]
        #expect(cells(hub: h, fields: fields, styles: [:], level: .glyph, now: now).isEmpty)
        #expect(cells(hub: h, fields: fields, styles: [:], level: .island, now: now).isEmpty)
    }

    // MARK: Pairs and validity

    @Test func pairsAreSymmetricAndNamed() {
        #expect(ReadoutPairs.partner(of: "network.down") == "network.up")
        #expect(ReadoutPairs.partner(of: "network.up") == "network.down")
        #expect(ReadoutPairs.partner(of: "storage.write") == "storage.read")
        #expect(ReadoutPairs.partner(of: "cpu.load.pCluster") == "cpu.load.eCluster")
        #expect(ReadoutPairs.partner(of: "power.systemIn") == "power.systemLoad")
        #expect(ReadoutPairs.partner(of: "battery.percent") == nil)
    }

    @Test func aPairDrawsTheFieldOverItsPartner() {
        let cell = cells(hub: hub(ranges[1]), fields: [ReadoutPin(metric: "network.down")],
                         styles: ["network.down": "pair"], now: now)[0]
        #expect(cell.text.hasPrefix("↓ "))
        #expect(cell.text.hasSuffix("1.20MB/s"))
        guard case .pair(let second) = cell.kind else { Issue.record("not a pair"); return }
        #expect(second.hasPrefix("↑ "))
        #expect(second.hasSuffix("34.0kB/s"))
        #expect(cell.width == cell.textWidth)
        // The partner is read through the same ambient subscription.
        #expect(ReadoutCellSource.ids(for: [ReadoutPin(metric: "network.down")], styles: ["network.down": "pair"])
                == ["network.down", "network.up"])
    }

    @Test func stylesAreValidOnlyWhereTheyCanDraw() {
        let catalog = Dictionary(uniqueKeysWithValues: cellCatalog().map { ($0.id, $0) })
        let available = Set(catalog.keys)
        func valid(_ id: MetricID, _ latest: MetricValue? = nil) -> [ReadoutCellStyle] {
            ReadoutCellStyle.valid(for: catalog[id]!, latest: latest, available: available)
        }
        #expect(valid("battery.percent") == [.value, .ring, .bar, .trend])
        #expect(valid("cpu.load.perCore") == [.value, .ring, .bar, .cores])
        #expect(valid("network.down") == [.value, .trend, .pair])
        #expect(valid("network.down", .number(5)) == [.value, .trend, .pair])
        #expect(ReadoutCellStyle.valid(for: catalog["network.down"]!, latest: nil, available: ["network.down"]) == [.value, .trend])
        #expect(valid("cpu.coreMap", .text("E 0–5")) == [.value])
    }

    @Test func anInvalidStoredStyleDrawsAsValue() {
        let h = hub(ranges[1])
        let ring = cells(hub: h, fields: [ReadoutPin(metric: "network.down")], styles: ["network.down": "ring"], now: now)[0]
        #expect(ring.kind == .value)
        let unknown = cells(hub: h, fields: [ReadoutPin(metric: "battery.percent")], styles: ["battery.percent": "nope"], now: now)[0]
        #expect(unknown.kind == .value)
        let noVector = cells(hub: h, fields: [ReadoutPin(metric: "cpu.load.perCore")], styles: ["cpu.load.perCore": "cores"], now: now)[0]
        #expect(noVector.kind == .value)
    }

    @Test func storedStylesRoundTrip() {
        var styles: [String: String] = [:]
        styles = ReadoutCellStyle.setting(.ring, for: "battery.percent", in: styles)
        #expect(styles == ["battery.percent": "ring"])
        #expect(ReadoutCellStyle.stored("battery.percent", in: styles) == .ring)
        styles = ReadoutCellStyle.setting(.value, for: "battery.percent", in: styles)
        #expect(styles.isEmpty)
        #expect(SettingKey<[String: String]>.readoutCellStyles.name == "island.readout.cellStyles")
        #expect(InMemorySettings().get(.readoutCellStyles).isEmpty)
    }

    // MARK: Pictures

    @Test func ringAndBarAreQuantised() {
        let h = hub(["battery.percent": 50])
        let ring = cells(hub: h, fields: [ReadoutPin(metric: "battery.percent")], styles: ["battery.percent": "ring"], now: now)[0]
        #expect(ring.kind == .ring(step: 16))
        let bar = cells(hub: h, fields: [ReadoutPin(metric: "battery.percent")], styles: ["battery.percent": "bar"], now: now)[0]
        #expect(bar.kind == .bar(step: 14))
    }

    @Test func trendPointsArePerColumnAndBreakAtGaps() {
        let samples = [MetricSample(date: now.addingTimeInterval(-119), value: 10),
                       MetricSample(date: now.addingTimeInterval(-60), value: 20),
                       MetricSample(date: now, value: 30),
                       MetricSample(date: now.addingTimeInterval(-500), value: 99)]   // outside the window
        let points = ReadoutCellLayout.trendPoints(samples, now: now)
        #expect(points.count == 28)
        #expect(points.first == 0)
        #expect(points.last == ReadoutCellLayout.trendLevels)
        #expect(points.filter { $0 >= 0 }.count == 3)
        #expect(ReadoutCellLayout.trendPoints([], now: now).allSatisfy { $0 == -1 })
        let flat = ReadoutCellLayout.trendPoints([MetricSample(date: now, value: 5)], now: now)
        #expect(flat.last == ReadoutCellLayout.trendLevels / 2)
    }

    @Test func coresFollowTheCoreMapPFirst() {
        let order = ReadoutCoreOrder.parse("E 0–5 · P 6–9")
        #expect(order == ReadoutCoreOrder(order: [6, 7, 8, 9, 0, 1, 2, 3, 4, 5], clusterBreak: 4))
        #expect(ReadoutCoreOrder.parse("garbage") == nil)
        #expect(ReadoutCoreOrder.parse("P 0-3")?.clusterBreak == nil)
        let vector: [Double] = [0, 0, 0, 0, 0, 0, 100, 100, 50, 50]
        let (levels, clusterBreak) = ReadoutCellLayout.coreLevels(vector, order: order, range: 0...100)
        #expect(levels == [12, 12, 6, 6, 0, 0, 0, 0, 0, 0])
        #expect(clusterBreak == 4)
        // A map that does not match the vector draws in natural order.
        let (natural, none) = ReadoutCellLayout.coreLevels([100, 0], order: order, range: 0...100)
        #expect(natural == [12, 0])
        #expect(none == nil)
    }
}
