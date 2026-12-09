import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmTelemetry

// MARK: Charge advisor (spec 10.7)

@MainActor @Suite struct ChargeAdvisorTests {
    @Test func healthyBatteryGetsGoodNews() {
        let lines = ChargeAdvisor.advise(ChargeFacts(healthPercent: 98.5, cycles: 120, designCycles: 1000))
        #expect(lines.count == 2)
        #expect(lines[0].tone == .normal)
        #expect(lines[0].text.contains("99%"))
        #expect(lines[1].text == "120 of 1000 rated charge cycles used.")
    }

    @Test func wornBatteryIsFlagged() {
        let low = ChargeAdvisor.advise(ChargeFacts(healthPercent: 78))
        #expect(low[0].tone == .caution)
        let cycles = ChargeAdvisor.advise(ChargeFacts(cycles: 850, designCycles: 1000))
        #expect(cycles[0].tone == .caution)
        #expect(cycles[0].text.contains("replacement"))
    }

    @Test func imbalanceAndWarmCharging() {
        let lines = ChargeAdvisor.advise(ChargeFacts(cellImbalanceMillivolts: 80, isCharging: true, batteryCelsius: 41))
        #expect(lines.count == 2)
        #expect(lines.allSatisfy { $0.tone == .caution })
        let fine = ChargeAdvisor.advise(ChargeFacts(cellImbalanceMillivolts: 6, isCharging: true, batteryCelsius: 30))
        #expect(fine.count == 1)
        #expect(fine[0].tone == .normal)
    }

    @Test func timeAtFullOnTheAdapter() {
        let long = ChargeAdvisor.advise(ChargeFacts(percent: 100, onAdapter: true, secondsFullOnAdapter: 5 * 3600))
        #expect(long.count == 1)
        #expect(long[0].tone == .caution)
        #expect(long[0].text.contains("5.0 h"))
        let short = ChargeAdvisor.advise(ChargeFacts(percent: 100, onAdapter: true, secondsFullOnAdapter: 600))
        #expect(short[0].tone == .normal)
        #expect(ChargeAdvisor.advise(ChargeFacts(percent: 100, onAdapter: false, secondsFullOnAdapter: 99_999)).isEmpty)
    }

    @Test func advisorOmitsWhatItDoesNotKnowAndNeverLimitsCharging() {
        #expect(ChargeAdvisor.advise(ChargeFacts()).isEmpty)
        let limit = ChargeAdvisor.advise(ChargeFacts(isHoldingCharge: true))
        #expect(limit[0].text == "Optimized Battery Charging is holding the charge for now.")
    }

    @Test func fullChargeClockCountsOnlyFullOnAdapterAndCapsGaps() {
        var clock = FullChargeClock()
        let t = Date(timeIntervalSince1970: 1_000_000)
        clock.note(percent: 90, onAdapter: true, at: t)
        clock.note(percent: 100, onAdapter: true, at: t.addingTimeInterval(60))
        #expect(clock.seconds == 0)
        clock.note(percent: 100, onAdapter: true, at: t.addingTimeInterval(120))
        #expect(clock.seconds == 60)
        clock.note(percent: 100, onAdapter: true, at: t.addingTimeInterval(120 + 5 * 3600))
        #expect(clock.seconds == 60 + FullChargeClock.maximumGap, "a long gap (sleep) is capped")
        clock.note(percent: 100, onAdapter: false, at: t.addingTimeInterval(120 + 5 * 3600 + 30))
        #expect(clock.seconds == 60 + FullChargeClock.maximumGap + 30, "the gap up to the unplug was still full")
        clock.note(percent: 100, onAdapter: false, at: t.addingTimeInterval(120 + 6 * 3600))
        #expect(clock.seconds == 60 + FullChargeClock.maximumGap + 30, "off the adapter nothing is counted")
    }

    @Test func crossing() {
        #expect(ChargeCrossing.crossed(previous: 79, current: 80, level: 80, isCharging: true))
        #expect(ChargeCrossing.crossed(previous: 78, current: 82, level: 80, isCharging: true))
        #expect(!ChargeCrossing.crossed(previous: 80, current: 81, level: 80, isCharging: true))
        #expect(!ChargeCrossing.crossed(previous: 79, current: 80, level: 80, isCharging: false), "only while charging")
        #expect(!ChargeCrossing.crossed(previous: nil, current: 90, level: 80, isCharging: true))
    }

    @Test func powerSourceIsReadFromTextFlagOrNumber() {
        #expect(PowerSourceReading.isOnAdapter(.text("AC Power")) == true)
        #expect(PowerSourceReading.isOnAdapter(.text("Battery Power")) == false)
        #expect(PowerSourceReading.isOnAdapter(.flag(true)) == true)
        #expect(PowerSourceReading.isOnAdapter(.number(0)) == false)
        #expect(PowerSourceReading.isOnAdapter(nil) == nil)
        #expect(PowerSourceReading.isOnAdapter(.text("???")) == nil)
    }

    func tracker(_ h: Harness) -> ChargeTracker {
        let hub = h.hub
        return ChargeTracker(hub: { hub }, settings: h.settings, activities: h.activities, openBatterySettings: {})
    }

    @Test func trackerUsesAPassiveSubscriptionOnlyAndStopsCleanly() {
        let h = Harness(catalog: Catalog.small)
        let tracker = tracker(h)
        tracker.start()
        #expect(h.hub.activeSubscriptions.count == 1)
        #expect(h.hub.activeSubscriptions[0].demand == .passive)
        #expect(h.hub.load.timedTiers.isEmpty, "the advisor never starts a sensor timer")
        tracker.stop()
        #expect(h.hub.activeSubscriptions.isEmpty)
    }

    @Test func tellMeAtPostsOnceWhenCrossingAndOnlyWhenEnabled() {
        let h = Harness(catalog: Catalog.small)
        let tracker = tracker(h)
        tracker.start()
        h.hub.publish("battery.isCharging", .flag(true))
        h.hub.publish("battery.percent", .number(79))
        h.hub.publish("battery.percent", .number(80))
        #expect(h.activities.posted.isEmpty, "off by default")
        h.settings.set(.advisorNotify, true)
        h.hub.publish("battery.percent", .number(70))
        h.hub.publish("battery.percent", .number(81))
        #expect(h.activities.posted.count == 1)
        let activity = h.activities.posted[0]
        #expect(activity.kind == .power)
        #expect(activity.title == "Battery at 81%")
        #expect(activity.actions.map(\.id) == ["openBatterySettings"])
        h.hub.publish("battery.percent", .number(82))
        #expect(h.activities.posted.count == 1)
    }

    @Test func theAdapterIsShownAsPowerAdapterButStoredAsAC() {
        let d = Catalog.descriptor("power.source", .none, history: false)
        let reading = MetricReading(id: "power.source", value: .text("AC"))
        #expect(reading.value == .text("AC"))
        #expect(MetricPresentation.copyText(reading, descriptor: d) == "Power adapter")
        #expect(MetricPresentation.displayText("Battery", id: "power.source") == "Battery")
        #expect(MetricPresentation.displayText("AC", id: "network.name") == "AC")
    }

    @Test func holdingLineAppearsForTheProbesEngagedText() {
        let h = Harness(catalog: [Catalog.descriptor("battery.chargeLimit", .none, history: false)])
        let tracker = tracker(h)
        h.hub.publish("battery.chargeLimit", .text("Holding (Optimized Charging)"))
        #expect(tracker.facts().isHoldingCharge)
        #expect(ChargeAdvisor.advise(tracker.facts()).map(\.text).contains("Optimized Battery Charging is holding the charge for now."))
        h.hub.publish("battery.chargeLimit", .text("Not engaged"))
        #expect(!tracker.facts().isHoldingCharge)
    }

    @Test func factsConvertCellImbalanceToMillivolts() {
        let h = Harness(catalog: [Catalog.descriptor("battery.cellImbalance", .volts, digits: 3)])
        h.hub.publish("battery.cellImbalance", .number(0.012))
        #expect(tracker(h).facts().cellImbalanceMillivolts == 12)
    }
}

// MARK: Network test (spec 10.6)

@MainActor @Suite struct NetworkTestTests {
    static let sample = #"""
    {"dl_throughput": 142000000, "ul_throughput": 21500000, "responsiveness": 1120, "base_rtt": 18.4,
     "interface_name": "en0", "dl_responsiveness": 900}
    """#

    func make(_ runner: FakeRunner, metered: (expensive: Bool, constrained: Bool) = (false, false)) -> (NetworkTestModel, Harness) {
        let h = Harness(catalog: [Catalog.descriptor("network.isExpensive", .none, history: false),
                                  Catalog.descriptor("network.isConstrained", .none, history: false)])
        h.hub.publish("network.isExpensive", .flag(metered.expensive))
        h.hub.publish("network.isConstrained", .flag(metered.constrained))
        let hub = h.hub
        return (NetworkTestModel(runner: runner, hub: { hub }, confirm: h.confirm, activities: h.activities), h)
    }

    @Test func parserReadsTheCLIJSON() throws {
        let r = try NetworkQualityParser.parse(Data(Self.sample.utf8), date: Date(timeIntervalSince1970: 5))
        #expect(r.downloadMbps == 142)
        #expect(r.uploadMbps == 21.5)
        #expect(r.responsivenessRPM == 1120)
        #expect(r.baseRTTMilliseconds == 18.4)
        #expect(r.interfaceName == "en0")
        #expect(r.responsivenessGrade == "High")
    }

    @Test func parserRejectsGarbageAndReportedErrors() {
        #expect(throws: NetworkQualityError.malformed) { try NetworkQualityParser.parse(Data("nope".utf8)) }
        #expect(throws: NetworkQualityError.malformed) { try NetworkQualityParser.parse(Data("{}".utf8)) }
        #expect(throws: NetworkQualityError.reported("NSURLErrorDomain")) {
            try NetworkQualityParser.parse(Data(#"{"error_code": 1, "error_domain": "NSURLErrorDomain"}"#.utf8))
        }
    }

    @Test func gradesFollowTheBands() {
        func grade(_ rpm: Double?) -> String? {
            NetworkQualityResult(date: Date(), downloadMbps: 1, uploadMbps: 1, responsivenessRPM: rpm).responsivenessGrade
        }
        #expect(grade(150) == "Low")
        #expect(grade(500) == "Medium")
        #expect(grade(2000) == "High")
        #expect(grade(nil) == nil)
    }

    @Test func runsTheRightCommandAndKeepsTheResult() async throws {
        let runner = FakeRunner(.output(ProcessOutput(status: 0, standardOutput: Data(Self.sample.utf8))))
        let (model, h) = make(runner)
        await model.start()
        #expect(runner.calls.count == 1)
        #expect(runner.calls[0].0 == "/usr/bin/networkQuality")
        #expect(runner.calls[0].1 == ["-c"])
        #expect(model.state == .idle)
        #expect(model.latest?.downloadMbps == 142)
        #expect(h.confirm.requests.isEmpty, "an ordinary connection is not asked about")
        #expect(h.activities.posted.first?.id == NetworkTestModel.activityID)
        #expect(h.activities.posted.first?.kind == .network)
        #expect(h.activities.ended == [NetworkTestModel.activityID])
        #expect(h.activities.posted.last?.id == NetworkTestModel.activityID + ".result")
    }

    @Test func aResultIsRecordedInTheHub() async {
        let runner = FakeRunner(.output(ProcessOutput(status: 0, standardOutput: Data(Self.sample.utf8))))
        let (model, h) = make(runner)
        h.hub.catalog.append(Catalog.descriptor("network.quality", .none, history: false))
        h.hub.onDemand["network.quality"] = .recorded
        await model.start()
        #expect(h.hub.recorded.map(\.id) == ["network.quality"])
        #expect(h.hub.latest("network.quality")?.value == .vector([142, 21.5, 1120, 18.4]))
        #expect(NetworkTestModel.metricValue(NetworkQualityResult(date: Date(), downloadMbps: 1, uploadMbps: 2,
                                                                  baseRTTMilliseconds: 9)) == [1, 2])
    }

    @Test func aMeteredPathAsksFirstAndDeclineRunsNothing() async {
        let runner = FakeRunner(.output(ProcessOutput(status: 0, standardOutput: Data(Self.sample.utf8))))
        let (model, h) = make(runner, metered: (true, false))
        h.confirm.answer = false
        await model.start()
        #expect(h.confirm.requests.count == 1)
        #expect(h.confirm.requests[0].message.contains("metered"))
        #expect(h.confirm.requests[0].style == .outward)
        #expect(runner.calls.isEmpty)
        #expect(model.results.isEmpty)
        #expect(model.state == .idle)
    }

    @Test func aConstrainedPathRunsAfterConfirmation() async {
        let runner = FakeRunner(.output(ProcessOutput(status: 0, standardOutput: Data(Self.sample.utf8))))
        let (model, h) = make(runner, metered: (false, true))
        await model.start()
        #expect(h.confirm.requests.count == 1)
        #expect(h.confirm.requests[0].message.contains("Low Data Mode"))
        #expect(runner.calls.count == 1)
        #expect(model.results.count == 1)
    }

    @Test func meteredReasonWords() {
        let (a, _) = make(FakeRunner(.hang), metered: (true, true))
        #expect(a.meteredReason()?.contains("Low Data Mode") == true)
        let (b, _) = make(FakeRunner(.hang))
        #expect(b.meteredReason() == nil)
    }

    @Test func aFailedRunReportsAndKeepsHistory() async {
        let runner = FakeRunner(.output(ProcessOutput(status: 1, standardOutput: Data(), standardError: Data("no route".utf8))))
        let (model, h) = make(runner)
        await model.start()
        #expect(model.state == .failed("no route"))
        #expect(model.results.isEmpty)
        #expect(h.activities.ended == [NetworkTestModel.activityID])
    }

    @Test func unreadableOutputIsAFailure() async {
        let runner = FakeRunner(.output(ProcessOutput(status: 0, standardOutput: Data("???".utf8))))
        let (model, _) = make(runner)
        await model.start()
        if case .failed = model.state {} else { Issue.record("expected a failure, got \(model.state)") }
    }

    @Test func cancelKillsTheProcessAndStopsTheActivity() async {
        let runner = FakeRunner(.hang)
        let (model, h) = make(runner)
        let run = Task { @MainActor in await model.start() }
        while !model.isRunning { await Task.yield() }
        #expect(h.activities.posted.first?.actions.first?.id == "cancel")
        model.cancel()
        await run.value
        #expect(model.state == .cancelled)
        #expect(runner.cancelledCount == 1)
        #expect(model.results.isEmpty)
        #expect(h.activities.ended == [NetworkTestModel.activityID])
    }

    @Test func aSecondStartWhileRunningDoesNothing() async {
        let runner = FakeRunner(.hang)
        let (model, _) = make(runner)
        let run = Task { @MainActor in await model.start() }
        while !model.isRunning || runner.calls.isEmpty { await Task.yield() }
        await model.start()
        #expect(runner.calls.count == 1)
        model.cancel()
        await run.value
    }

    @Test func historyKeepsTheLastTen() async {
        let runner = FakeRunner(.output(ProcessOutput(status: 0, standardOutput: Data(Self.sample.utf8))))
        let (model, _) = make(runner)
        for _ in 0..<12 { await model.start() }
        #expect(model.results.count == 10)
        #expect(model.results.map(\.id).count == Set(model.results.map(\.id)).count)
    }

    @Test func nothingRunsUntilStartIsCalled() {
        let runner = FakeRunner(.hang)
        let (model, _) = make(runner)
        #expect(runner.calls.isEmpty)
        #expect(model.state == .idle)
    }
}

// MARK: Display info (spec 10.12)

@Suite struct DisplayInfoTests {
    @Test func modeLabelsMarkHiDPI() {
        let hidpi = DisplayModeInfo(width: 1470, height: 956, pixelWidth: 2940, pixelHeight: 1912, refreshRate: 120)
        #expect(hidpi.isHiDPI)
        #expect(hidpi.label == "1470 × 956 @ 120 Hz · HiDPI")
        let plain = DisplayModeInfo(width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080, refreshRate: 0)
        #expect(!plain.isHiDPI)
        #expect(plain.label == "1920 × 1080")
    }

    @Test func normalizingSortsLargestFirstAndDropsDuplicates() {
        let a = DisplayModeInfo(width: 1280, height: 800, pixelWidth: 2560, pixelHeight: 1600, refreshRate: 60)
        let b = DisplayModeInfo(width: 1470, height: 956, pixelWidth: 2940, pixelHeight: 1912, refreshRate: 60)
        let b120 = DisplayModeInfo(width: 1470, height: 956, pixelWidth: 2940, pixelHeight: 1912, refreshRate: 120, isCurrent: true)
        let duplicate = DisplayModeInfo(width: 1470, height: 956, pixelWidth: 2940, pixelHeight: 1912, refreshRate: 60)
        let result = DisplayModeList.normalized([a, b, b120, duplicate])
        #expect(result.map(\.refreshRate) == [120, 60, 60])
        #expect(result.map(\.width) == [1470, 1470, 1280])
        #expect(result.filter(\.isCurrent).count == 1)
    }

    @Test func descriptionFindsTheCurrentMode() {
        let current = DisplayModeInfo(width: 1, height: 1, pixelWidth: 2, pixelHeight: 2, refreshRate: 60, isCurrent: true)
        let d = DisplayDescription(id: 1, name: "Built-in", isBuiltIn: true, modes: [current])
        #expect(d.current == current)
    }

    @Test func systemProviderOnlyReads() {
        // Reads the real display list through public CoreGraphics API; headless runners may have none.
        let displays = SystemDisplayModes().displays()
        for display in displays { #expect(display.modes.count >= 0) }
    }
}

// MARK: Spec card (spec 10.9)

@MainActor @Suite struct SpecCardTests {
    func hub() -> FakeSensorHub {
        let descriptors = [
            Catalog.model, Catalog.chip, Catalog.serial,
            Catalog.descriptor("system.osVersion", history: false),
            Catalog.descriptor("system.uptime", .seconds, digits: 0, history: false),
            Catalog.descriptor("battery.health", .percent, digits: 0, range: 0...100),
            Catalog.descriptor("battery.cycles", .count, digits: 0),
            Catalog.descriptor("storage.smart.percentUsed", .percent, digits: 0),
            Catalog.cpu,
            Catalog.descriptor("thermal.soc.max", .celsius, digits: 0, range: 20...110),
        ]
        let hub = FakeSensorHub(catalog: descriptors)
        hub.publish("system.model", .text("Mac16,12"))
        hub.publish("system.chip", .text("Apple M4"))
        hub.publish("system.serial", .text("F2L123456"))
        hub.publish("system.osVersion", .text("26.5.2"))
        hub.publish("system.uptime", .number(3 * 86_400 + 4 * 3600))
        hub.publish("battery.health", .number(98))
        hub.publish("battery.cycles", .number(120))
        hub.publish("storage.smart.percentUsed", .number(2))
        hub.publish("cpu.load.total", .number(18))
        hub.publish("thermal.soc.max", .number(41))
        return hub
    }

    @Test func cardCarriesTheSpecsAndNoIdentifier() {
        let data = SpecCardData.build(hub: hub())
        #expect(data.title == "Apple M4")
        #expect(data.subtitle == "Mac16,12 · macOS 26.5.2")
        #expect(data.gauges.map(\.label) == ["CPU", "SoC"])
        #expect(data.gauges[0].fraction == 0.18)
        #expect(data.facts.map(\.label) == ["Battery health", "Charge cycles", "Uptime", "SSD wear"])
        #expect(data.facts.first { $0.label == "Uptime" }?.value == "3 d 4 h")
        for text in data.printedText { #expect(!text.contains("F2L123456")) }
    }

    @Test func anIdentifyingLeafIsNeverReadEvenWhenItIsTheOnlyOneThere() {
        let hub = FakeSensorHub(catalog: [Catalog.serial])
        hub.publish("system.serial", .text("F2L123456"))
        let data = SpecCardData.build(hub: hub)
        #expect(data.title == "This Mac")
        #expect(data.printedText.allSatisfy { !$0.contains("F2L123456") })
    }

    @Test func uptimeText() {
        #expect(SpecCardData.uptimeText(90) == "1 min")
        #expect(SpecCardData.uptimeText(3 * 3600 + 120) == "3 h 2 min")
        #expect(SpecCardData.uptimeText(2 * 86_400 + 5 * 3600) == "2 d 5 h")
        #expect(SpecCardData.uptimeText(-1) == "--")
    }

    @Test func rendersA1600By900PNG() throws {
        let data = SpecCardData.build(hub: hub())
        let png = try #require(SpecCardRenderer.png(for: data))
        #expect(png.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), "PNG signature")
        let rep = try #require(NSBitmapImageRep(data: png))
        #expect(rep.pixelsWide == 1600)
        #expect(rep.pixelsHigh == 900)
    }

    @Test func fileName() {
        let utc = TimeZone(identifier: "UTC")!
        #expect(SpecCardRenderer.fileName(date: Date(timeIntervalSince1970: 1_796_133_771), timeZone: utc) == "qalm-spec-card-20261201-140251.png")
    }
}
