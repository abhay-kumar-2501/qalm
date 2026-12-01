import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmTelemetry

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func series(_ values: [Double], step: TimeInterval = 1, start: Date = t0) -> [MetricSample] {
    values.enumerated().map { MetricSample(date: start.addingTimeInterval(Double($0.offset) * step), value: $0.element) }
}

// MARK: - Tokens

@Suite struct InstrumentTokenTests {
    @Test func intensityRampIsMonotonicWithAFloor() {
        #expect(IntensityRamp.opacity(0) == 0.06)
        #expect(IntensityRamp.opacity(1) == 1)
        #expect(IntensityRamp.opacity(0, increasedContrast: true) == 0.18)
        #expect(IntensityRamp.opacity(.nan) == 0.06)
        #expect(IntensityRamp.opacity(2) == 1)
        var last = -1.0
        for i in 0...20 {
            let o = IntensityRamp.opacity(Double(i) / 20)
            #expect(o > last)
            last = o
        }
        let table = IntensityRamp.alphaTable(increasedContrast: false)
        #expect(table.count == 256 && table[0] == 15 && table[255] == 255)
    }

    @Test func sentenceCaseKeepsAcronyms() {
        #expect(KitText.sentenceCase("Battery & Power") == "Battery & power")
        #expect(KitText.sentenceCase("CPU & GPU") == "CPU & GPU")
        #expect(KitText.sentenceCase("Audio & Capture") == "Audio & capture")
        #expect(KitText.sentenceCase("Overview") == "Overview")
    }

    @Test func motionIsOffWhenHeldOrReduced() {
        #expect(Instrument.resolved(Instrument.settle, reduceMotion: false, motion: InstrumentMotion()) != nil)
        #expect(Instrument.resolved(Instrument.settle, reduceMotion: true, motion: InstrumentMotion()) == nil)
        #expect(Instrument.resolved(Instrument.settle, reduceMotion: false, motion: InstrumentMotion(allowed: false)) == nil)
        #expect(!InstrumentMotion(allowed: true, lowPower: true).allowsFlow)
    }

    @Test func kitTextFormatsAndSpeaks() {
        let d = Catalog.descriptor("power.systemLoad", .watts)
        #expect(KitText.value(7.12, d) == "7.1\u{2009}W")
        #expect(KitText.value(nil, d) == "--")
        #expect(KitText.spoken(7.12, d) == "7.1 watts")
        #expect(KitText.split("41.2\u{2009}°C") == ("41.2", "°C"))
    }
}

// MARK: - Decimator

@Suite struct DecimatorTests {
    @Test func smallInputIsUnchanged() {
        let s = series([1, 2, 3])
        #expect(Decimator.minMax(s, columns: 10, from: t0, to: t0.addingTimeInterval(10)) == s)
    }

    @Test func boundsPointsToTwoPerColumnAndKeepsExtremes() {
        let values = (0..<2400).map { sin(Double($0) / 37) * 10 + ($0 == 1234 ? 50 : 0) }
        let s = series(values, step: 0.25)
        let out = Decimator.minMax(s, columns: 100, from: t0, to: t0.addingTimeInterval(600))
        #expect(out.count <= 200)
        #expect(out.map(\.value).max() == values.max())
        #expect(out.map(\.value).min() == values.min())
        #expect(zip(out, out.dropFirst()).allSatisfy { $0.date <= $1.date })
    }

    @Test func dropsSamplesOutsideTheWindow() {
        let s = series(Array(repeating: 1, count: 50))
        let out = Decimator.minMax(s, columns: 5, window: 10, now: t0.addingTimeInterval(49))
        #expect(out.allSatisfy { $0.date >= t0.addingTimeInterval(39) })
    }
}

// MARK: - Sparkline

@Suite struct SparklineGeometryTests {
    @Test func periodIsTheMedianGap() {
        #expect(SparklineGeometry.period(series([1, 2, 3, 4], step: 2)) == 2)
        #expect(SparklineGeometry.period(series([1])) == nil)
    }

    @Test func gapsBreakTheLine() {
        var s = series([1, 2, 3, 4])
        s += series([5, 6], start: t0.addingTimeInterval(60))
        #expect(SparklineGeometry.segments(s).map(\.count) == [4, 2])
        let withNaN = series([1, .nan, 3, 4])
        #expect(SparklineGeometry.segments(withNaN).map(\.count) == [1, 2])
    }

    @Test func domainPadsOrUsesTheAbsoluteRange() {
        let d = SparklineGeometry.domain([series([10, 20])])
        #expect(abs(d.lowerBound - 9.2) < 1e-9 && abs(d.upperBound - 20.8) < 1e-9)
        #expect(SparklineGeometry.domain([series([10, 20])], absolute: 0...100) == 0...100)
        let flat = SparklineGeometry.domain([series([5, 5])])
        #expect(flat.lowerBound < 5 && flat.upperBound > 5)
        #expect(SparklineGeometry.domain([]) == 0...1)
    }

    @Test func timeMapsOnAFixedWindow() {
        let now = t0.addingTimeInterval(600)
        #expect(SparklineGeometry.x(now, now: now, window: 600, width: 300) == 300)
        #expect(SparklineGeometry.x(t0, now: now, window: 600, width: 300) == 0)
        #expect(SparklineGeometry.x(t0.addingTimeInterval(300), now: now, window: 600, width: 300) == 150)
        #expect(SparklineGeometry.y(100, domain: 0...100, height: 50) == 0)
        #expect(SparklineGeometry.y(0, domain: 0...100, height: 50) == 50)
        #expect(SparklineGeometry.y(200, domain: 0...100, height: 50) == 0)
    }

    @Test func monotoneTangentsNeverOvershoot() {
        let p = [CGPoint(x: 0, y: 10), CGPoint(x: 10, y: 0), CGPoint(x: 20, y: 0), CGPoint(x: 30, y: 10)]
        let m = SparklineGeometry.monotoneTangents(p)
        // A flat run keeps flat tangents: the curve cannot dip below 0 between points 1 and 2.
        #expect(m[1] == 0 && m[2] == 0)
        #expect(SparklineGeometry.monotonePath(p).boundingRect.minY >= -1e-9)
        #expect(SparklineGeometry.monotoneTangents([CGPoint(x: 0, y: 0)]) == [0])
    }

    @Test func nearestSample() {
        let s = series([1, 2, 3], step: 10)
        #expect(SparklineGeometry.nearest(s, to: t0.addingTimeInterval(12))?.value == 2)
        #expect(SparklineGeometry.nearest([], to: t0) == nil)
    }
}

// MARK: - Scales

@Suite struct ScaleGeometryTests {
    @Test func fillsFromZeroOrTheLeftEdge() {
        #expect(ScaleGeometry.fill(value: 50, range: 0...100) == (0, 0.5))
        #expect(ScaleGeometry.fill(value: -5, range: -10...10) == (0.25, 0.5))
        #expect(ScaleGeometry.fill(value: 5, range: -10...10) == (0.5, 0.75))
        #expect(ScaleGeometry.fill(value: nil, range: 0...100) == (0, 0))
        #expect(ScaleGeometry.fill(value: 200, range: 0...100) == (0, 1))
        #expect(ScaleGeometry.fill(value: nil, range: 0...100, band: 14...82) == (0.14, 0.82))
    }

    @Test func thresholdsComeFromTheDescriptorInOrder() {
        let d = Catalog.descriptor("battery.percent", .percent, range: 0...100, warnBelow: 20, criticalBelow: 10)
        #expect(ScaleGeometry.thresholds(d) == [.init(10, .warning), .init(20, .caution)])
        let t = Catalog.descriptor("thermal.soc.max", .celsius, range: 20...110, warnAbove: 95, criticalAbove: 105)
        #expect(ScaleGeometry.thresholds(t).map(\.value) == [95, 105])
    }

    @Test func ticksAndWitness() {
        #expect(ScaleGeometry.majorTicks.count == 5 && ScaleGeometry.minorTicks.count == 4)
        #expect(ScaleGeometry.ticks(every: 100, in: 0...500) == [0, 0.2, 0.4, 0.6, 0.8, 1])
        #expect(ScaleGeometry.ticks(every: 0, in: 0...500).isEmpty)
        #expect(ScaleGeometry.witness(series([3, 9, 1, .nan])) == 1...9)
        #expect(ScaleGeometry.witness([]) == nil)
        #expect(ScaleGeometry.state(-75, thresholds: [.init(-70, .caution), .init(-80, .warning)], below: true) == .caution)
        #expect(ScaleGeometry.state(-85, thresholds: [.init(-70, .caution), .init(-80, .warning)], below: true) == .warning)
    }

    @Test func stepLevelLightsAtLeastOneForAnyFlow() {
        #expect(StepLevel.filled(0, steps: 6) == 0)
        #expect(StepLevel.filled(0.001, steps: 6) == 1)
        #expect(StepLevel.filled(0.5, steps: 6) == 3)
        #expect(StepLevel.filled(2, steps: 6) == 6)
    }

    @Test func complicationDialSweeps270Degrees() {
        #expect(ComplicationGeometry.degrees(0) == 135)
        #expect(ComplicationGeometry.degrees(1) == 405)
        #expect(ComplicationGeometry.degrees(0.5) == 270)
        let top = ComplicationGeometry.point(0.5, center: .zero, radius: 10)
        #expect(abs(top.x) < 1e-9 && abs(top.y + 10) < 1e-9)
    }

    @Test func complicationReadingSpeaksItsRange() {
        let d = Catalog.descriptor("cpu.load.total", .percent, digits: 0, range: 0...100)
        let r = ComplicationReading(label: "CPU", descriptor: d, value: 18, samples: series([4, 61, 18]))
        #expect(r.spokenValue == "18 percent, normal. Last 10 minutes 4 to 61 percent.")
        #expect(r.fraction == 0.18)
        #expect(ComplicationReading(label: "CPU", descriptor: nil, value: nil).spokenValue == "no reading")
    }
}

// MARK: - Power flow

@Suite struct PowerFlowGeometryTests {
    @Test func ceilingIsSteppedAndCoversTheAdapter() {
        #expect(PowerFlowGeometry.ceiling(history: [7.1, 28.6, -9]) == 35)
        #expect(PowerFlowGeometry.ceiling(history: [3]) == 10)
        #expect(PowerFlowGeometry.ceiling(history: [3], adapterWatts: 30) == 35)
        #expect(PowerFlowGeometry.ceiling(history: [-45]) == 70)
        #expect(PowerFlowGeometry.ceiling(history: [500]) == 140)
        #expect(PowerFlowGeometry.ceiling(history: []) == 10)
    }

    @Test func widthsAreProportionalWithAHairlineFloor() {
        #expect(PowerFlowGeometry.width(35, ceiling: 35) == 56)
        #expect(PowerFlowGeometry.width(17.5, ceiling: 35) == 28)
        #expect(PowerFlowGeometry.width(0.03, ceiling: 140) == 1)
        #expect(PowerFlowGeometry.width(0.01, ceiling: 10) == 0)
        #expect(PowerFlowGeometry.width(500, ceiling: 35) == 56)
        #expect(PowerFlowGeometry.width(.nan, ceiling: 35) == 0)
    }

    @Test func flowsWhileChargingOnAC() {
        let rails = [PowerFlowGeometry.Rail(id: "cpu.power.p", label: "P", watts: 0.5),
                     PowerFlowGeometry.Rail(id: "gpu.power", label: "G", watts: 0.2)]
        let f = PowerFlowGeometry.flows(.init(systemIn: 28.6, systemLoad: 7.1, battery: 21.6, rails: rails))
        #expect(f.adapterToJunction == 28.6)
        #expect(f.junctionToSystem == 7.1)
        #expect(f.junctionToBattery == 21.6)
        #expect(f.batteryToJunction == 0)
        #expect(abs((f.rest ?? 0) - 6.4) < 1e-9)
    }

    @Test func flowsOnBattery() {
        let f = PowerFlowGeometry.flows(.init(systemIn: 0, systemLoad: 7.1, battery: -7.3))
        #expect(f.adapterToJunction == 0)
        #expect(f.junctionToSystem == 7.3)
        #expect(f.batteryToJunction == 7.3)
        #expect(f.rest == nil)
    }

    @Test func residualIsNeverNegative() {
        #expect(PowerFlowGeometry.residual(load: 7.05, rails: [0.51, 0.30, 0.17]) > 6)
        #expect(PowerFlowGeometry.residual(load: 1, rails: [2]) == 0)
    }

    @Test func layoutFollowsTheReferenceFrames() {
        let l = PowerFlowGeometry.layout(width: 560, rowCount: 8)
        #expect(abs(l.adapter.width - 106.4) < 1e-9 && l.adapter.minY == 44)
        #expect(l.junction == CGPoint(x: 560 * 0.34, y: 80))
        #expect(l.rows.count == 8 && l.rows.first!.minY >= 8 && l.rows.last!.maxY <= 240)
        #expect(PowerFlowGeometry.layout(width: 560, rowCount: 0).rows.isEmpty)
        let stack = PowerFlowGeometry.stack([4, 2], center: 80, gap: 1)
        #expect(stack[0].top == 76.5 && stack[1].bottom == 83.5)
    }

    @Test func spokenSummaryNamesThePresentParts() {
        var data = PowerFlowData()
        data.onAC = true
        data.readings = .init(systemIn: 28.6, systemLoad: 7.1, battery: 21.6,
                              rails: [.init(id: "cpu.power.p", label: "P-cores", watts: 0.51)])
        data.batteryPercent = 82
        #expect(data.spokenSummary == "Adapter 28.6 watts in. Battery charging at 21.6 watts, 82 percent. System using 7.1 watts: P-cores 0.5.")
        #expect(PowerFlowDiagram.duration(4320) == "1 h 12 min")
        #expect(PowerFlowDiagram.duration(600) == "10 min")
    }
}

// MARK: - Parsers

@Suite struct TextParserTests {
    @Test func coreMapParsesRangesAndLists() throws {
        let map = try #require(CoreMapText.parse("E 0–5 · P 6–9"))
        #expect(map.order == [6, 7, 8, 9, 0, 1, 2, 3, 4, 5])
        #expect(map.labels.prefix(5) == ["P1", "P2", "P3", "P4", "E1"])
        #expect(map.clusterBreak == 4)
        #expect(map.reorder(Array(0..<10).map(Double.init)) == [6, 7, 8, 9, 0, 1, 2, 3, 4, 5])
        #expect(CoreMapText.parse("P 1,3,5 · E 0-2")?.efficiency == [0, 1, 2])
        #expect(CoreMapText.parse("E 4")?.clusterBreak == nil)
        #expect(CoreMapText.parse("nonsense") == nil)
        #expect(CoreMapText.parse("") == nil)
        #expect(CoreMapText.parse(nil) == nil)
    }

    @Test func dvfsTablesParse() throws {
        let t = try #require(DVFSTableText.parse("E 900–2892 MHz (3): 900 1080 2892 · P 912–4464 MHz (2): 912 4464 · GPU 338–1578 MHz (3): 338 338 1578"))
        #expect(t.efficiency == [900, 1080, 2892])
        #expect(t.performance == [912, 4464])
        #expect(t.gpu == [338, 1578])
        #expect(DVFSTableText.parse("garbage") == nil)
    }

    @Test func eventLinesSplitTimesAndPercents() {
        let log = EventLines.rows("12-01 14:02:10 Sleep\n12-01 14:30:00 Wake\nodd line")
        #expect(log.count == 3)
        #expect(log[0].time == "12-01 14:02:10" && log[0].text == "Sleep")
        #expect(log[2].time == nil && log[2].text == "odd line")
        let top = EventLines.rows("WindowServer 12% · Safari 9%")
        #expect(top.map(\.text) == ["WindowServer", "Safari"])
        #expect(top.map(\.percent) == [12, 9])
        #expect(EventLines.rows("  ").isEmpty)
    }
}

// MARK: - Trails

@Suite @MainActor struct VectorTrailTests {
    @Test func bucketsAreMeansOfTwoSeconds() {
        let trail = VectorTrail(range: 0...100)
        trail.append([10, 50], at: t0)
        trail.append([30, 50], at: t0.addingTimeInterval(1))
        #expect(trail.rows == 2)
        #expect(trail.filledColumns == 1)
        let v = trail.value(row: 0, column: VectorTrail.columns - 1)
        #expect(v.map { abs($0 - 20) < 0.5 } == true)
        trail.append([90, 0], at: t0.addingTimeInterval(2))
        #expect(trail.filledColumns == 2)
        #expect(trail.value(row: 0, column: VectorTrail.columns - 1).map { abs($0 - 90) < 0.5 } == true)
        #expect(trail.value(row: 0, column: 0) == nil)
        #expect(trail.latest == [90, 0])
        #expect(trail.extremes[0].low == 10 && trail.extremes[0].high == 90)
    }

    @Test func aLongGapClearsSkippedColumnsAndOldDataScrollsOut() {
        let trail = VectorTrail(range: 0...100)
        trail.append([50], at: t0)
        trail.append([50], at: t0.addingTimeInterval(20))
        #expect(trail.filledColumns == 2)
        trail.append([50], at: t0.addingTimeInterval(20 + 2 * Double(VectorTrail.columns)))
        #expect(trail.filledColumns == 1)
        trail.append([50], at: t0)   // late reading for a closed bucket is dropped
        #expect(trail.filledColumns == 1)
    }

    @Test func lengthChangeResetsAndImageMatchesSize() throws {
        let trail = VectorTrail(range: 0...100)
        trail.append([1, 2, 3], at: t0)
        trail.append([1, 2], at: t0.addingTimeInterval(2))
        #expect(trail.rows == 2 && trail.filledColumns == 1)
        let image = try #require(trail.image())
        #expect(image.width == VectorTrail.columns * 4 && image.height == 2)
        #expect(trail.image(horizontalScale: 1)?.width == VectorTrail.columns)
        #expect(VectorTrail(range: 0...1).image() == nil)
        #expect(VectorTrail.byte(50, range: 0...100) == 127)
        #expect(VectorTrail.byte(.nan, range: 0...100) == 0)
    }

    @Test func samplerFeedsTrailsEvenWhileFrozen() {
        let hub = FakeSensorHub(catalog: [Catalog.cores])
        let sampler = TelemetrySampler(hub: { hub })
        sampler.show(visible: ["cpu.load.perCore"])
        let trail = sampler.trail(for: "cpu.load.perCore")
        #expect(trail != nil)
        hub.publish("cpu.load.perCore", .vector([10, 20]), date: t0)
        sampler.setFrozen(true)
        hub.publish("cpu.load.perCore", .vector([30, 40]), date: t0.addingTimeInterval(4))
        #expect(trail?.filledColumns == 2)
        #expect(sampler.model(for: "cpu.load.perCore")?.reading?.value == .vector([10, 20]))
        sampler.close()
        #expect(sampler.trail(for: "cpu.load.perCore") == nil)
    }

    @Test func samplerHoldsGlancesPassively() {
        let hub = FakeSensorHub(catalog: [Catalog.cpu, Catalog.power])
        let sampler = TelemetrySampler(hub: { hub })
        sampler.show(visible: ["battery.power"], header: [], passive: ["cpu.load.total", "battery.power"])
        #expect(hub.activeSubscriptions.contains { $0.ids == ["cpu.load.total"] && $0.demand == .passive })
        #expect(!hub.activeSubscriptions.contains { $0.demand == .passive && $0.ids.contains("battery.power") })
        sampler.setCovered(true)
        #expect(hub.activeSubscriptions.contains { $0.ids == ["cpu.load.total"] && $0.demand == .passive })
        sampler.close()
        #expect(hub.activeSubscriptions.isEmpty)
    }
}

// MARK: - Heroes

@Suite struct HeroGeometryTests {
    @Test func heatmapRowsFollowTheCoreMap() {
        let rows = HeatmapRows.make(map: CoreMapText.parse("E 0–5 · P 6–9"), count: 10)
        #expect(rows.order.first == 6 && rows.labels.first == "P1" && rows.clusterBreak == 4)
        let plain = HeatmapRows.make(map: nil, count: 3)
        #expect(plain.labels == ["1", "2", "3"] && plain.clusterBreak == nil)
        // A map that does not match the vector is ignored.
        #expect(HeatmapRows.make(map: CoreMapText.parse("E 0–5 · P 6–9"), count: 8).clusterBreak == nil)
        let tops = HeatmapGeometry.rowTops(count: 10, clusterBreak: 4)
        #expect(tops[3] == 39 && tops[4] == 58)
        #expect(HeatmapGeometry.height(count: 10, clusterBreak: 4) == 135)
        #expect(HeatmapGeometry.row(at: 40, tops: tops) == 3)
        #expect(HeatmapGeometry.row(at: 54, tops: tops) == nil)
        #expect(HeatmapGeometry.column(at: 0, width: 300) == 0)
        #expect(HeatmapGeometry.column(at: 299.9, width: 300) == 299)
        #expect(HeatmapGeometry.column(at: 300, width: 300) == nil)
    }

    @Test func dvfsLadderPositions() {
        let table: [Double] = [912, 2000, 4464]
        #expect(DVFSLadderGeometry.position(912, table: table) == 0)
        #expect(DVFSLadderGeometry.position(4464, table: table) == 1)
        #expect(DVFSLadderGeometry.position(nil, table: table) == nil)
        #expect(DVFSLadderGeometry.position(1000, table: []) == nil)
        #expect(DVFSLadderGeometry.rungs(table).count == 3)
        #expect(DVFSLadderGeometry.label(2140) == "2.14 GHz")
        #expect(DVFSLadderGeometry.label(893) == "893 MHz")
    }

    @Test func dieMapGrids() {
        #expect(DieMapGeometry.grid(count: 4, rows: 2) == (2, 2))
        #expect(DieMapGeometry.grid(count: 6, rows: 2) == (3, 2))
        #expect(DieMapGeometry.grid(count: 10, rows: 2) == (5, 2))
        #expect(DieMapGeometry.grid(count: 0, rows: 2) == (0, 0))
        let cells = DieMapGeometry.cells(count: 4, rows: 2, in: CGRect(x: 0, y: 0, width: 43, height: 23), gap: 3)
        #expect(cells.count == 4 && cells[3] == CGRect(x: 23, y: 13, width: 20, height: 10))
    }

    @Test func thermalMapping() {
        #expect(ThermalMapGeometry.pressureIndex("Moderate") == 1)
        #expect(ThermalMapGeometry.pressureIndex("level 9") == nil)
        #expect(ThermalMapGeometry.pressureState(0) == .normal && ThermalMapGeometry.pressureState(3) == .warning)
        #expect(ThermalMapGeometry.headroomText(41, limit: 95) == "54 °C below the caution limit")
        #expect(ThermalMapGeometry.headroomText(98, limit: 95) == "3 °C over the caution limit")
        #expect(ThermalMapGeometry.sensorSummary([26.6, 32.3, 30]) == "3 sensors · 26.6 to 32.3 °C · spread 5.7 °C")
        #expect(ThermalMapGeometry.coolingTags("PASSIVE · NO FAN") == ["Passive", "No fan"])
        for rect in ThermalMapGeometry.regions.values { #expect(ThermalMapGeometry.outline.contains(rect)) }
    }

    @Test func batteryPackArithmetic() {
        let d = BatteryPackGeometry.deviations([3.858, 3.861, 3.857])
        #expect(d.map { Int($0.rounded()) } == [-1, 2, -2])
        #expect(BatteryPackGeometry.deviationText(1.2) == "+1 mV")
        #expect(BatteryPackGeometry.deviationText(-2) == "−2 mV")
        #expect(BatteryPackGeometry.dailyRange("14–82%") == 14...82)
        #expect(BatteryPackGeometry.dailyRange("n/a") == nil)
        #expect(BatteryPackGeometry.notChargingReason("none") == nil)
        #expect(BatteryPackGeometry.notChargingReason("Optimised charging") == "Optimised charging")
        #expect(BatteryPackGeometry.ratio(88, 1000) == 0.088)
        #expect(BatteryPackGeometry.ratio(88, nil) == nil)
        #expect(BatteryPackView.grouped(4566) == "4,566")
    }

    @Test func tileRules() {
        let ranged = Catalog.descriptor("battery.percent", .percent, range: 0...100)
        let plain = Catalog.descriptor("power.systemLoad", .watts)
        #expect(TileLayout.kind(.number(1), descriptor: ranged) == .ranged)
        #expect(TileLayout.kind(.number(1), descriptor: plain) == .plain)
        #expect(TileLayout.kind(.vector([1]), descriptor: plain) == .vector)
        #expect(TileLayout.kind(nil, descriptor: plain) == .empty)
        #expect(TileLayout.height(.ranged, hasTrend: true) == 124)
        #expect(TileLayout.height(.ranged, hasTrend: false) == 92)
        #expect(TileLayout.height(.text, hasTrend: false) == 72)
        #expect(TileLayout.isFresh(age: 2, period: 1) == true)
        #expect(TileLayout.isFresh(age: 4, period: 1) == false)
        #expect(TileLayout.isFresh(age: 4, period: nil) == nil)
        #expect(TileLayout.minMax(series([1, 3]), plain) == "1.0 – 3.0\u{2009}W")
    }

    @Test func sidebarGlance() throws {
        let d = Catalog.descriptor("thermal.soc.max", .celsius, range: 20...110, warnAbove: 95, criticalAbove: 105)
        let now = t0.addingTimeInterval(600)
        let samples = series(Array(repeating: 40, count: 600))
        let g = try #require(SidebarGlance.make(descriptor: d, reading: MetricReading(id: d.id, value: .number(96.4), date: now),
                                                samples: samples, now: now))
        #expect(g.text == "96\u{2009}°C")
        #expect(g.state == .caution)
        #expect(g.samples.count == 120)
        #expect(g.spoken(d) == "96 degrees Celsius, caution")
        #expect(SidebarGlance.make(descriptor: d, reading: nil, samples: [], now: now) == nil)
        #expect(TelemetryColumns.showsFullSidebar(windowWidth: 1040))
        #expect(!TelemetryColumns.showsFullSidebar(windowWidth: 900))
        #expect(TelemetryColumns.inspectorOverlays(windowWidth: 800))
    }
}
