import Foundation
import QalmCore
import Testing
@testable import QalmTelemetry

@MainActor @Suite struct PresentationTests {
    @Test func copyTextIsValueThinSpaceUnit() {
        let reading = MetricReading(id: "battery.power", value: .number(21.56))
        #expect(MetricPresentation.copyText(reading, descriptor: Catalog.power) == "+21.6\u{2009}W")
        let negative = MetricReading(id: "battery.power", value: .number(-8.34))
        #expect(MetricPresentation.copyText(negative, descriptor: Catalog.power) == "-8.3\u{2009}W")
        let percent = MetricReading(id: "battery.percent", value: .number(82))
        #expect(MetricPresentation.copyText(percent, descriptor: Catalog.percent) == "82\u{2009}%")
        #expect(MetricPresentation.copyText(.init(id: "network.vpn", value: .flag(true)), descriptor: Catalog.vpn) == "ON")
        #expect(MetricPresentation.copyText(.init(id: "system.chip", value: .text("Apple M4")), descriptor: Catalog.chip) == "Apple M4")
        #expect(MetricPresentation.copyText(.init(id: "cpu.load.perCore", value: .vector([1, 2])), descriptor: Catalog.cores) == "1\u{2009}%, 2\u{2009}%")
    }

    @Test func preciseTextAddsTwoDigitsAndCapsAtSix() {
        let reading = MetricReading(id: "battery.power", value: .number(21.5612345))
        #expect(MetricPresentation.preciseText(reading, descriptor: Catalog.power) == "+21.561\u{2009}W")
        let wide = Catalog.descriptor("battery.voltage", .volts, digits: 5)
        #expect(MetricPresentation.preciseText(.init(id: "battery.voltage", value: .number(12.1234567)), descriptor: wide) == "12.123457\u{2009}V")
    }

    @Test func signedOnlyForSignedQuantities() {
        #expect(MetricPresentation.isSigned(Catalog.power))
        #expect(!MetricPresentation.isSigned(Catalog.percent))
        #expect(MetricPresentation.isSigned(Catalog.descriptor("x.y", .celsius, range: -10...50)))
    }

    @Test func stateFollowsThresholds() {
        let d = Catalog.percent
        #expect(MetricPresentation.state(.init(id: d.id, value: .number(50)), descriptor: d) == .normal)
        #expect(MetricPresentation.state(.init(id: d.id, value: .number(15)), descriptor: d) == .caution)
        #expect(MetricPresentation.state(.init(id: d.id, value: .number(5)), descriptor: d) == .warning)
        #expect(MetricPresentation.state(.init(id: d.id, value: .vector([50, 5])), descriptor: d) == .warning)
        #expect(MetricPresentation.state(.init(id: d.id, value: .text("x")), descriptor: d) == .normal)
        #expect(MetricPresentation.state(nil, descriptor: d) == .normal)
    }

    @Test func fractionClampsInsideTheRange() {
        #expect(MetricPresentation.fraction(50, range: 0...100) == 0.5)
        #expect(MetricPresentation.fraction(150, range: 0...100) == 1)
        #expect(MetricPresentation.fraction(-5, range: 0...100) == 0)
        #expect(MetricPresentation.fraction(5, range: nil) == nil)
        #expect(MetricPresentation.fraction(.nan, range: 0...1) == nil)
    }

    @Test func truthiness() {
        #expect(MetricPresentation.isTruthy(.flag(true)))
        #expect(!MetricPresentation.isTruthy(.flag(false)))
        #expect(MetricPresentation.isTruthy(.number(2)))
        #expect(!MetricPresentation.isTruthy(.number(0)))
        #expect(!MetricPresentation.isTruthy(.text("Nominal")))
        #expect(MetricPresentation.isTruthy(.text("Utun3")))
        #expect(!MetricPresentation.isTruthy(.vector([])))
    }

    @Test func sourceClassAndChips() {
        #expect(SourceClass(.publicAPI("a")) == .publicAPI)
        #expect(SourceClass(.commandLine("a")) == .publicAPI)
        #expect(SourceClass(.undocumentedKey("a")) == .undocumented)
        #expect(SourceClass(.privateFramework("a")) == .privateFramework)
        #expect(SourceClass.undocumented.rawValue == "U")
        #expect(MetricPresentation.sourceChip(.privateFramework("a")) == "Private framework")
        #expect(MetricPresentation.sourceChip(.commandLine("a")) == "CLI")
        #expect(MetricPresentation.sourceChip(.derived("a")) == "Derived")
    }

    @Test func rateLabels() {
        let ac = { (d: SampleDemand?, cap: SampleDemand) in MetricPresentation.rateLabel(demand: d, cap: cap, onBattery: false, lowPower: false) }
        #expect(ac(.live, .fast) == "1.0 Hz")
        #expect(ac(.fast, .fast) == "4.0 Hz")
        #expect(ac(.fast, .live) == "1.0 Hz", "the probe's cap wins")
        #expect(MetricPresentation.rateLabel(demand: .fast, cap: .fast, onBattery: true, lowPower: false) == "2.0 Hz")
        #expect(MetricPresentation.rateLabel(demand: .live, cap: .fast, onBattery: true, lowPower: true) == "0.5 Hz")
        #expect(ac(.ambient, .fast) == "0.2 Hz")
        #expect(ac(.event, .fast) == "Event")
        #expect(ac(nil, .fast) == "OFF")
    }

    @Test func ageLabels() {
        #expect(MetricPresentation.ageLabel(0.44) == "0.4 s")
        #expect(MetricPresentation.ageLabel(42) == "42 s")
        #expect(MetricPresentation.ageLabel(300) == "5 min")
        #expect(MetricPresentation.ageLabel(-1) == "--")
    }

    @Test func thresholdText() {
        let d = Catalog.descriptor("a.b", .celsius, digits: 0, warnAbove: 80, criticalAbove: 95, warnBelow: 5)
        #expect(MetricPresentation.thresholdText(d) == "WARN ≥ 80\u{2009}°C · CRIT ≥ 95\u{2009}°C · WARN ≤ 5\u{2009}°C")
        #expect(MetricPresentation.thresholdText(Catalog.power) == nil)
    }

    @Test func seriesStats() {
        let s = SeriesStats([1, 2, 6].map { MetricSample(date: Date(), value: $0) })
        #expect(s?.min == 1)
        #expect(s?.max == 6)
        #expect(s?.average == 3)
        #expect(SeriesStats([]) == nil)
    }

    @Test func balanceGeometry() {
        #expect(BalanceGeometry.halfRange(value: 3, range: nil) == 10)
        #expect(BalanceGeometry.halfRange(value: 22, range: nil) == 40)
        #expect(BalanceGeometry.halfRange(value: 0, range: -30...20) == 30)
        let up = BalanceGeometry.span(value: 5, halfRange: 10)
        #expect(up.start == 0.5 && up.end == 0.75)
        let down = BalanceGeometry.span(value: -10, halfRange: 10)
        #expect(down.start == 0 && down.end == 0.5)
        let clamped = BalanceGeometry.span(value: 100, halfRange: 10)
        #expect(clamped.end == 1)
        let flat = BalanceGeometry.span(value: .nan, halfRange: 10)
        #expect(flat.start == 0.5 && flat.end == 0.5)
    }

    @Test func vectorBarHeights() {
        #expect(VectorBars.heights([0, 50, 100], range: 0...100) == [0, 0.5, 1])
        #expect(VectorBars.heights([], range: nil).isEmpty)
        #expect(VectorBars.heights([5, 5], range: nil) == [1, 1])
        #expect(VectorBars.heights([.nan], range: 0...100) == [0])
    }

    @Test func trendChartSummaryAndRange() {
        let t0 = Date(timeIntervalSince1970: 0)
        let trend = [MetricSample(date: t0, value: 29.84), MetricSample(date: t0.addingTimeInterval(600), value: 33.1)]
        #expect(TrendChart.summary(trend) == "last 10 minutes: minimum 29.8, maximum 33.1")
        #expect(TrendChart.summary([]) == "no data")
        #expect(TrendChart.range(trend) == 29.84...33.1)
    }

    // MARK: Annunciator

    func lamps(_ values: [MetricID: MetricValue], available: Set<MetricID>? = nil) -> [AnnunciatorLamp] {
        AnnunciatorLamp.lamps(reading: { id in values[id].map { MetricReading(id: id, value: $0) } },
                              available: { available?.contains($0) ?? (values[$0] != nil) })
    }

    @Test func lampsLightFromTheirLeaves() {
        let l = lamps(["battery.percent": .number(8), "battery.isCharging": .flag(false), "thermal.state": .text("Serious"),
                       "memory.pressureLevel": .number(2), "network.vpn": .flag(true), "audio.input.inUse": .flag(true),
                       "camera.inUse": .flag(false), "power.lowPowerMode": .flag(true), "power.assertions": .number(0)])
        func level(_ id: String) -> MetricState?? { l.first { $0.id == id }.map(\.level) }
        #expect(level("lowBatt") == .some(.warning))
        #expect(level("thermal") == .some(.warning))
        #expect(level("memPress") == .some(.caution))
        #expect(level("vpn") == .some(.normal))
        #expect(level("micLive") == .some(.caution))
        #expect(level("camLive") == .some(nil))
        #expect(level("lowPwr") == .some(.caution))
        #expect(level("awake") == .some(nil))
        #expect(l.count == 8)
        // Labels are sentence case, and VoiceOver reads label and state.
        let memPress = l.first { $0.id == "memPress" }
        #expect(memPress?.label == "Memory pressure")
        #expect(memPress.map(StatusGrid.spoken) == "Memory pressure, caution")
        #expect(l.first { $0.id == "vpn" }.map(StatusGrid.spoken) == "VPN, on")
        #expect(l.first { $0.id == "camLive" }.map(StatusGrid.spoken) == "Camera in use, off")
    }

    @Test func lowBatteryLampIsOffWhileCharging() {
        let l = lamps(["battery.percent": .number(8), "battery.isCharging": .flag(true)])
        #expect(l.first { $0.id == "lowBatt" }?.isLit == false)
    }

    @Test func lampsForAbsentLeavesAreLeftOut() {
        let l = lamps(["network.vpn": .flag(false)])
        #expect(l.map(\.id) == ["vpn"])
        #expect(lamps([:]).isEmpty)
    }

    @Test func thermalLampReadsNumbersAndFlags() {
        #expect(lamps(["thermal.state": .number(0)]).first?.isLit == false)
        #expect(lamps(["thermal.state": .number(1)]).first?.level == .caution)
        #expect(lamps(["thermal.state": .number(3)]).first?.level == .warning)
        #expect(lamps(["thermal.state": .text("Nominal")]).first?.isLit == false)
    }
}
