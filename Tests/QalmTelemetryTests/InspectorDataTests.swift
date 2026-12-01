import Foundation
import QalmCore
import Testing
@testable import QalmTelemetry

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func series(_ values: [Double], step: TimeInterval = 1) -> [MetricSample] {
    values.enumerated().map { MetricSample(date: t0.addingTimeInterval(Double($0) * step), value: $1) }
}

@Suite struct SeriesStatsAdditionsTests {
    @Test func standardDeviationIsPopulation() throws {
        let stats = try #require(SeriesStats(series([2, 4, 4, 4, 5, 5, 7, 9])))
        #expect(stats.average == 5)
        #expect(abs(stats.standardDeviation - 2) < 1e-12)
        #expect(stats.count == 8)
    }

    @Test func flatSeriesHasZeroDeviationAndSlope() throws {
        let stats = try #require(SeriesStats(series([3, 3, 3])))
        #expect(stats.standardDeviation == 0)
        #expect(stats.slope == 0)
    }

    @Test func slopeIsPerMinute() throws {
        // +1 per second is +60 per minute.
        let stats = try #require(SeriesStats(series([0, 1, 2, 3, 4])))
        #expect(abs((stats.slope ?? 0) - 60) < 1e-9)
        // -2 per minute sampled every 30 s.
        let falling = try #require(SeriesStats(series([10, 9, 8, 7], step: 30)))
        #expect(abs((falling.slope ?? 0) + 2) < 1e-9)
    }

    @Test func slopeNeedsTwoDistinctDates() throws {
        #expect(try #require(SeriesStats(series([5]))).slope == nil)
        let same = [MetricSample(date: t0, value: 1), MetricSample(date: t0, value: 2)]
        #expect(try #require(SeriesStats(same)).slope == nil)
    }

    @Test func nonFiniteSamplesAreIgnored() throws {
        let stats = try #require(SeriesStats(series([1, .nan, 3, .infinity])))
        #expect(stats.count == 2)
        #expect(stats.min == 1 && stats.max == 3 && stats.average == 2)
        #expect(SeriesStats(series([.nan])) == nil)
    }

    @Test func histogramCountsEveryValueOnce() throws {
        let stats = try #require(SeriesStats(series((0...99).map(Double.init))))
        let bins = stats.histogram(bins: 20)
        #expect(bins.count == 20)
        #expect(bins.reduce(0, +) == 100)
        #expect(bins.allSatisfy { $0 == 5 })
        #expect(stats.bin(of: 99, bins: 20) == 19)
        #expect(stats.bin(of: 0, bins: 20) == 0)
        #expect(stats.bin(of: 500, bins: 20) == 19)
        #expect(stats.bin(of: -5, bins: 20) == 0)
        #expect(stats.bin(of: .nan, bins: 20) == nil)
        #expect(stats.histogram(bins: 0).isEmpty)
    }

    @Test func flatHistogramUsesTheMiddleBin() throws {
        let stats = try #require(SeriesStats(series([7, 7, 7])))
        let bins = stats.histogram(bins: 20)
        #expect(bins[10] == 3)
        #expect(bins.reduce(0, +) == 3)
        #expect(stats.bin(of: 7, bins: 20) == 10)
    }
}

@Suite struct InspectorDecimatorTests {
    @Test func shortInputIsUnchanged() {
        let s = series([1, 2, 3, 4])
        #expect(Decimator.minMax(s, columns: 2) == s)
        #expect(Decimator.minMax(s, columns: 0) == s)
        #expect(Decimator.minMax([], columns: 10).isEmpty)
    }

    @Test func boundsToTwoPointsPerColumnAndKeepsPeaks() {
        var values = (0..<2400).map { sin(Double($0) / 50) }
        values[1234] = 9
        values[777] = -9
        let s = series(values, step: 0.25)
        let out = Decimator.minMax(s, columns: 150)
        #expect(out.count <= 300)
        #expect(out.contains { $0.value == 9 })
        #expect(out.contains { $0.value == -9 })
        #expect(zip(out, out.dropFirst()).allSatisfy { $0.date < $1.date })
        #expect(out.first == s.first)
    }

    @Test func dropsNonFiniteWhenDecimating() {
        let s = series((0..<100).map { $0 % 10 == 0 ? .nan : Double($0) })
        let out = Decimator.minMax(s, columns: 10)
        #expect(out.allSatisfy { $0.value.isFinite })
        #expect(out.count <= 20)
    }
}

@Suite struct InspectorContentTests {
    @Test func relatedAreSameSubBranchInCatalogue() {
        let catalog = ["battery.power", "battery.voltage", "battery.amperage", "battery.percent", "power.systemLoad"]
            .map { Catalog.descriptor(MetricID($0)) }
        let related = InspectorContent.related(to: "battery.power", catalog: catalog).map(\.id)
        // "Electrical": voltage and amperage are in the catalogue; cell voltages are not.
        #expect(related == ["battery.voltage", "battery.amperage"])
        #expect(InspectorContent.related(to: "not.a.leaf", catalog: catalog).isEmpty)
        #expect(InspectorContent.related(to: "battery.power", catalog: catalog, limit: 1).count == 1)
    }

    @Test func provenanceWords() {
        #expect(InspectorContent.classTag(.publicAPI("x")) == "P")
        #expect(InspectorContent.classTag(.undocumentedKey("x")) == "U")
        #expect(InspectorContent.classTag(.privateFramework("x")) == "X")
        #expect(InspectorContent.classTag(.commandLine("x")) == "CLI")
        #expect(InspectorContent.classTag(.derived("x")) == "Derived")
        #expect(InspectorContent.sourceWords(.undocumentedKey("x")) == "Undocumented key")
        #expect(InspectorContent.sourceWords(.publicAPI("x")) == "Public API")
        #expect(InspectorContent.sourceWords(.commandLine("x")) == "Command-line tool")
        #expect(InspectorContent.taxonomyStatus("battery.power") == "Verified")
        #expect(InspectorContent.taxonomyStatus("battery.chargeLimit") == "Unverified")
        #expect(InspectorContent.taxonomyStatus("network.publicIP") == nil)
        #expect(InspectorContent.taxonomyStatus("made.up") == nil)
    }

    @Test func bufferFill() {
        #expect(InspectorContent.bufferFill(count: 600, capacity: 720) == .init(filled: 8, segments: 10, caption: "600 of 720"))
        #expect(InspectorContent.bufferFill(count: 720, capacity: 720).filled == 10)
        #expect(InspectorContent.bufferFill(count: 1, capacity: 720).filled == 1)
        #expect(InspectorContent.bufferFill(count: 715, capacity: 720).filled == 9)
        #expect(InspectorContent.bufferFill(count: 0, capacity: 720).filled == 0)
        #expect(InspectorContent.bufferFill(count: 5, capacity: 0) == .init(filled: 0, segments: 10, caption: "5 samples"))
    }

    @Test func readingLine() {
        let r = MetricReading(id: "battery.power", value: .number(1), quality: .estimated)
        #expect(InspectorContent.readingLine(r, age: 0.4, rate: "1.0 Hz") == "Estimated · 0.4 s ago · 1.0 Hz")
        #expect(InspectorContent.readingLine(nil, age: nil, rate: "OFF") == "No reading · OFF")
    }

    @Test func coreLabelsFromCoreMap() {
        let labels = InspectorContent.coreLabels("E 0–5 · P 6–9")
        #expect(labels?[0] == "E0")
        #expect(labels?[5] == "E5")
        #expect(labels?[6] == "P6")
        #expect(labels?[9] == "P9")
        #expect(InspectorContent.coreLabels("E 0-3, P 4-7")?[4] == "P4")
        #expect(InspectorContent.coreLabels("garbage") == nil)
    }

    @Test func vectorElements() {
        let perCore = InspectorContent.elements([10, 50, 100], descriptor: Catalog.cores, coreMap: "E 0–1 · P 2")
        #expect(perCore.map(\.label) == ["E0", "E1", "P2"])
        #expect(perCore.map(\.fraction) == [0.1, 0.5, 1])
        let unmapped = InspectorContent.elements([1, 2], descriptor: Catalog.cores, coreMap: nil)
        #expect(unmapped.map(\.label) == ["Core 0", "Core 1"])
        let cells = InspectorContent.elements([3.9, 4.2], descriptor: Catalog.descriptor("battery.cellVoltages", .volts), coreMap: nil)
        #expect(cells.map(\.label) == ["Cell 1", "Cell 2"])
        #expect(abs(cells[0].fraction - 3.9 / 4.2) < 1e-12)
    }

    @Test func limitsAreSentenceCase() {
        let d = Catalog.descriptor("thermal.soc.max", .celsius, digits: 0, warnAbove: 95, criticalAbove: 105)
        #expect(InspectorContent.limitsText(d) == "Caution ≥ 95\u{2009}°C · Warning ≥ 105\u{2009}°C"
            || InspectorContent.limitsText(d) == "Caution ≥ 95 °C · Warning ≥ 105 °C")
        #expect(InspectorContent.limitsText(Catalog.power) == nil)
        #expect(InspectorContent.limitsText(Catalog.percent)?.hasPrefix("Caution ≤ 20") == true)
    }

    @Test func statisticsCells() throws {
        let stats = try #require(SeriesStats(series([0, 1, 2, 3, 4])))
        let cells = InspectorContent.statistics(stats, now: 4, descriptor: Catalog.cpu)
        #expect(cells.map(\.label) == ["Now", "Min", "Avg", "Max", "σ", "Δ per min"])
        #expect(cells[5].value.hasPrefix("+60"))
        #expect(cells[5].value.hasSuffix("/min"))
    }

    @Test func activityRows() {
        let load = SensorLoad(timedTiers: [.live, .ambient], runningProbes: 14, timers: 2, samplesPerSecond: 12.34)
        let rows = InspectorContent.activity(load)
        #expect(rows.map(\.value) == ["14", "2", "12.3", "Ambient, Live"])
        #expect(InspectorContent.activity(.idle).last?.value == "None")
    }

    @Test func capLineUsesTheProbeCap() {
        let slow = FakeSensorHub.descriptor("battery.health", maxDemand: .slow)
        #expect(InspectorContent.capLine(slow, onBattery: false, lowPower: false) == "Cap 0.017 Hz")
        #expect(InspectorContent.capLine(Catalog.power, onBattery: false, lowPower: false) == "Cap 4.0 Hz")
        #expect(InspectorContent.capLine(Catalog.power, onBattery: true, lowPower: false) == "Cap 2.0 Hz")
    }
}

@Suite struct InspectorChartGeometryTests {
    @Test func gapsBreakTheLine() {
        var s = series([1, 2, 3, 4])
        s += series([5, 6]).map { MetricSample(date: $0.date.addingTimeInterval(60), value: $0.value) }
        let runs = InspectorChartGeometry.runs(s)
        #expect(runs.map(\.count) == [4, 2])
        let points = InspectorChartGeometry.points(s)
        #expect(Set(points.map(\.segment)) == [0, 1])
        #expect(InspectorChartGeometry.runs(series([1, .nan, 2])).count == 2)
    }

    @Test func pointsAreBounded() {
        let s = series((0..<2400).map { Double($0 % 37) }, step: 0.25)
        #expect(InspectorChartGeometry.points(s).count <= InspectorChartGeometry.maxPoints)
        #expect(InspectorChartGeometry.points([]).isEmpty)
    }

    @Test func yDomain() {
        let d = InspectorChartGeometry.yDomain(series([10, 20]))
        #expect(abs(d.lowerBound - 9.2) < 1e-9 && abs(d.upperBound - 20.8) < 1e-9)
        #expect(InspectorChartGeometry.yDomain(series([0, 0])) == 0...1)
        #expect(InspectorChartGeometry.yDomain(series([0, 100])).lowerBound == 0)
        #expect(InspectorChartGeometry.yDomain(series([-5, 5])).lowerBound < -5)
        #expect(InspectorChartGeometry.yDomain([]) == 0...1)
    }

    @Test func thresholdsOnlyInsideTheDomain() {
        let d = Catalog.descriptor("thermal.soc.max", .celsius, warnAbove: 40, criticalAbove: 95)
        let inside = InspectorChartGeometry.thresholds(d, in: 30...50)
        #expect(inside.map(\.state) == [.caution])
        #expect(inside.first?.label.hasPrefix("Caution 40") == true)
        #expect(InspectorChartGeometry.thresholds(d, in: 30...100).count == 2)
    }

    @Test func nearestPoint() {
        let points = InspectorChartGeometry.points(series([1, 2, 3]))
        #expect(InspectorChartGeometry.nearest(points, to: t0.addingTimeInterval(1.4))?.value == 2)
    }

    @Test func spokenSummary() {
        #expect(InspectorChartGeometry.summary([], descriptor: Catalog.cpu) == "No data")
        #expect(InspectorChartGeometry.summary(series([10, 30]), descriptor: Catalog.cpu).contains("maximum 30"))
    }
}
