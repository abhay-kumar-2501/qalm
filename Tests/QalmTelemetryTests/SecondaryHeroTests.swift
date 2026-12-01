import AppKit
import QalmCore
import SwiftUI
import Testing
@testable import QalmTelemetry

// Pure geometry, parsing and mapping of the secondary heroes (MirrorTrend, SignalCard,
// LuminanceScale, LidView, EventList and the page heroes), then render smoke tests that host each
// new view and each page hero offscreen in light and dark, with data and with missing metrics.

@MainActor @Suite struct SecondaryHeroGeometryTests {
    // MARK: MirrorTrend

    @Test func niceCeilingsAreOneTwoFive() {
        let cases: [(Double, Double)] = [(0, 1), (0.4, 1), (1, 1), (1.2, 2), (3, 5), (5, 5), (5.1, 10), (7, 10), (120, 200),
                                         (450, 500), (501, 1000), (1000, 1000), (2_400_000, 5_000_000)]
        for (value, expected) in cases {
            #expect(MirrorTrendGeometry.niceCeiling(value) == expected, "\(value)")
        }
        #expect(MirrorTrendGeometry.niceCeiling(.nan) == 1)
        #expect(MirrorTrendGeometry.niceCeiling(-4) == 1)
        #expect(MirrorTrendGeometry.niceCeiling(12, minimum: 1000) == 1000)
        #expect(MirrorTrendGeometry.niceCeiling(1500, minimum: 1000) == 2000)
    }

    @Test func ceilingIsIndependentPerSeriesAndWindowed() {
        let now = Date(timeIntervalSince1970: 10_000)
        let down = [MetricSample(date: now.addingTimeInterval(-30), value: 3_000_000), MetricSample(date: now, value: 900_000)]
        let up = [MetricSample(date: now.addingTimeInterval(-30), value: 400), MetricSample(date: now, value: 80)]
        let old = [MetricSample(date: now.addingTimeInterval(-9000), value: 9e12)] + up
        let from = now.addingTimeInterval(-600)
        #expect(MirrorTrendGeometry.ceiling(down, from: from, to: now) == 5_000_000)
        #expect(MirrorTrendGeometry.ceiling(up, from: from, to: now) == 500)
        #expect(MirrorTrendGeometry.ceiling(old, from: from, to: now) == 500, "samples outside the window do not count")
        #expect(MirrorTrendGeometry.ceiling([], from: from, to: now, minimum: 1000) == 1000)
    }

    @Test func mirroredYRunsAwayFromTheZeroLine() {
        let l = MirrorTrendGeometry.layout(height: 124)
        #expect(l.mid == 62)
        #expect(l.half == 60)
        #expect(MirrorTrendGeometry.y(0, ceiling: 100, mid: l.mid, half: l.half, mirrored: false) == 62)
        #expect(MirrorTrendGeometry.y(100, ceiling: 100, mid: l.mid, half: l.half, mirrored: false) == 2)
        #expect(MirrorTrendGeometry.y(100, ceiling: 100, mid: l.mid, half: l.half, mirrored: true) == 122)
        #expect(MirrorTrendGeometry.y(50, ceiling: 100, mid: l.mid, half: l.half, mirrored: true) == 92)
        #expect(MirrorTrendGeometry.y(500, ceiling: 100, mid: l.mid, half: l.half, mirrored: false) == 2, "clamps to the edge")
        #expect(MirrorTrendGeometry.y(-5, ceiling: 100, mid: l.mid, half: l.half, mirrored: false) == 62)
        #expect(MirrorTrendGeometry.y(.nan, ceiling: 100, mid: l.mid, half: l.half, mirrored: true) == 62)
    }

    @Test func pointsUseTheSparklineTimeMapping() {
        let now = Date(timeIntervalSince1970: 1000)
        let seg = [MetricSample(date: now.addingTimeInterval(-600), value: 0), MetricSample(date: now, value: 10)]
        let p = MirrorTrendGeometry.points(seg, now: now, window: 600, ceiling: 10, size: CGSize(width: 200, height: 124), mirrored: false)
        #expect(p.count == 2)
        #expect(p[0].x == 0)
        #expect(p[1].x == 200)
        #expect(p[1].y == 2)
    }

    // MARK: Signal card and channel strip

    @Test func channelSpansCoverTheBands() {
        #expect(ChannelStrip.Band.ghz24.channels == 1...14)
        #expect(ChannelStrip.Band.ghz5.channels == 36...165)
        #expect(ChannelStrip.Band.ghz6.channels == 1...233)
        #expect(ChannelStrip.centerMHz(channel: 1, band: .ghz24) == 2412)
        #expect(ChannelStrip.centerMHz(channel: 14, band: .ghz24) == 2484)
        #expect(ChannelStrip.centerMHz(channel: 36, band: .ghz5) == 5180)
        #expect(ChannelStrip.centerMHz(channel: 1, band: .ghz6) == 5955)
        #expect(ChannelStrip.centerMHz(channel: 233, band: .ghz6) == 7115)
        #expect(ChannelStrip.centerMHz(channel: 15, band: .ghz24) == nil)
        #expect(ChannelStrip.centerMHz(channel: 20, band: .ghz5) == nil)
    }

    @Test func occupiedSpanIsCentreAroundWidthAndClamped() throws {
        let six = try #require(ChannelStrip.occupied(channel: 6, widthMHz: 20, band: .ghz24))
        #expect(abs(six.start - 26.0 / 94) < 1e-9)
        #expect(abs(six.end - 46.0 / 94) < 1e-9)
        let first = try #require(ChannelStrip.occupied(channel: 36, widthMHz: 20, band: .ghz5))
        #expect(first.start == 0)
        #expect(abs(first.end - 20.0 / 665) < 1e-9)
        let wide = try #require(ChannelStrip.occupied(channel: 36, widthMHz: 160, band: .ghz5))
        #expect(wide.start == 0, "clamped to the strip")
        let last = try #require(ChannelStrip.occupied(channel: 165, widthMHz: 20, band: .ghz5))
        #expect(last.end == 1)
        let noWidth = try #require(ChannelStrip.occupied(channel: 6, widthMHz: nil, band: .ghz24))
        #expect(noWidth.end - noWidth.start == six.end - six.start, "20 MHz without a width")
        #expect(ChannelStrip.occupied(channel: 99, widthMHz: 20, band: .ghz24) == nil)
    }

    @Test func bandsChannelsAndWidthsParseTolerantly() {
        #expect(ChannelStrip.Band.parse("5 GHz") == .ghz5)
        #expect(ChannelStrip.Band.parse("2.4GHz") == .ghz24)
        #expect(ChannelStrip.Band.parse("6 GHz") == .ghz6)
        #expect(ChannelStrip.Band.parse(MetricValue.number(5180)) == .ghz5)
        #expect(ChannelStrip.Band.parse(MetricValue.number(2412)) == .ghz24)
        #expect(ChannelStrip.Band.parse(MetricValue.number(6)) == .ghz6)
        #expect(ChannelStrip.Band.parse("fast") == nil)
        #expect(ChannelStrip.Band.parse(nil as MetricValue?) == nil)
        #expect(ChannelStrip.Band.infer(channel: 6) == .ghz24)
        #expect(ChannelStrip.Band.infer(channel: 44) == .ghz5)
        #expect(ChannelStrip.Band.infer(channel: 0) == nil)
        #expect(ChannelStrip.channel(.text("36")) == 36)
        #expect(ChannelStrip.channel(.text("ch 149 (5 GHz)")) == 149)
        #expect(ChannelStrip.channel(.number(11)) == 11)
        #expect(ChannelStrip.channel(.text("n/a")) == nil)
        #expect(ChannelStrip.widthMHz(.text("80 MHz")) == 80)
        #expect(ChannelStrip.widthMHz(.number(160)) == 160)
        #expect(ChannelStrip.widthMHz(.flag(true)) == nil)
        #expect(ChannelStrip.firstNumber(in: "-61.5 dBm") == 61.5)
    }

    @Test func signalStateFollowsTheFixedMarks() {
        #expect(SignalCard.state(rssi: -55) == .normal)
        #expect(SignalCard.state(rssi: -70) == .caution)
        #expect(SignalCard.state(rssi: -75) == .caution)
        #expect(SignalCard.state(rssi: -80) == .warning)
        #expect(SignalCard.rssiRange == -90 ... -30)
        #expect(SignalCard.snrText(snr: 37, rssi: nil, noise: nil) == "SNR 37 dB")
        #expect(SignalCard.snrText(snr: nil, rssi: -58, noise: -95) == "SNR 37 dB")
        #expect(SignalCard.snrText(snr: nil, rssi: -58, noise: nil) == nil)
    }

    // MARK: Luminance

    @Test func luminanceRangeBrightnessAndEDR() throws {
        #expect(LuminanceGeometry.range(nits: 180, cap: 1000) == 0...1000)
        #expect(LuminanceGeometry.range(nits: 180, cap: nil) == 0...500)
        #expect(LuminanceGeometry.range(nits: 720, cap: nil) == 0...800)
        #expect(LuminanceGeometry.range(nits: nil, cap: 0) == 0...500)
        let marker = try #require(LuminanceGeometry.brightnessMarker(percent: 62))
        #expect(marker.fraction == 0.62)
        #expect(marker.edge == .below)
        #expect(LuminanceGeometry.brightnessMarker(percent: 140)?.fraction == 1)
        #expect(LuminanceGeometry.brightnessMarker(percent: nil) == nil)
        #expect(LuminanceGeometry.edrText(headroom: 1, potential: 2) == "EDR 1.0× of 2.0×")
        #expect(LuminanceGeometry.edrText(headroom: 1.5, potential: nil) == "EDR 1.5×")
        #expect(LuminanceGeometry.edrText(headroom: nil, potential: 2) == "EDR up to 2.0×")
        #expect(LuminanceGeometry.edrText(headroom: nil, potential: nil) == nil)
    }

    @Test func luxLevelIsLogFiveStep() {
        let cases: [(Double?, Int)] = [(nil, 0), (0, 0), (0.5, 0), (1, 1), (9.9, 1), (10, 2), (99, 2), (100, 3), (999, 3),
                                       (1000, 4), (9999, 4), (10_000, 5), (120_000, 5), (.nan, 0)]
        for (lux, expected) in cases {
            #expect(LuxLevel.filled(lux) == expected, "\(String(describing: lux))")
        }
        #expect(LuxLevel.steps == [1, 10, 100, 1000, 10_000])
        #expect(LuxLevel.word(300) == "Bright indoor")
    }

    // MARK: Lid

    @Test func lidAngleClampsAndTheEndPointTurns() throws {
        #expect(LidGeometry.clamp(-5) == 0)
        #expect(LidGeometry.clamp(112) == 112)
        #expect(LidGeometry.clamp(300) == 135)
        #expect(LidGeometry.clamp(.nan) == nil)
        #expect(LidGeometry.clamp(nil) == nil)
        let hinge = CGPoint(x: 50, y: 70)
        let flat = LidGeometry.lidEnd(hinge: hinge, length: 60, angle: 0)
        #expect(abs(flat.x - 110) < 1e-9 && abs(flat.y - 70) < 1e-9)
        let upright = LidGeometry.lidEnd(hinge: hinge, length: 60, angle: 90)
        #expect(abs(upright.x - 50) < 1e-9 && abs(upright.y - 10) < 1e-9)
        let back = LidGeometry.lidEnd(hinge: hinge, length: 60, angle: 200)
        let max = LidGeometry.lidEnd(hinge: hinge, length: 60, angle: 135)
        #expect(abs(back.x - max.x) < 1e-9, "angles past 135 degrees draw at 135")
        #expect(max.x < hinge.x && max.y < hinge.y)
        // The fully opened lid still fits the 120 pt canvas.
        let l = LidGeometry.layout()
        let end = LidGeometry.lidEnd(hinge: l.hinge, length: l.length, angle: 135)
        #expect(end.x >= 5.9)
        #expect(l.hinge.x + l.length <= LidGeometry.size.width)
        #expect(l.hinge.y - l.length >= 0)
    }

    @Test func lidPoseFallsBackToOpenOrClosed() throws {
        let verified = try #require(LidGeometry.pose(angle: 112, closed: false))
        #expect(verified.label == "112°" && verified.verified && verified.degrees == 112)
        let closedWithAngle = try #require(LidGeometry.pose(angle: 0, closed: true))
        #expect(closedWithAngle.label == "Closed" && closedWithAngle.degrees == 0)
        let closed = try #require(LidGeometry.pose(angle: nil, closed: true))
        #expect(closed.label == "Closed" && !closed.verified && closed.degrees == 0)
        let open = try #require(LidGeometry.pose(angle: nil, closed: false))
        #expect(open.label == "Open" && !open.verified && open.degrees == LidGeometry.unknownOpenAngle)
        #expect(LidGeometry.pose(angle: nil, closed: nil) == nil)
    }

    // MARK: Event list

    @Test func eventSymbolsFollowKeywords() {
        #expect(EventSymbol.of("Sleep (clamshell)") == .sleep)
        #expect(EventSymbol.of("DarkWake") == .wake)
        #expect(EventSymbol.of("Wake: lid open") == .wake)
        #expect(EventSymbol.of("Wake from sleep") == .wake, "the first keyword wins")
        #expect(EventSymbol.of("Sleep, wake in 2 h") == .sleep)
        #expect(EventSymbol.of("Screen locked") == .lock)
        #expect(EventSymbol.of("Unlocked by Apple Watch") == .lock)
        #expect(EventSymbol.of("Bluetooth block list") == .neutral, "words are matched whole")
        #expect(EventSymbol.of("Magic Keyboard connected") == .neutral)
        #expect(EventSymbol.of("") == .neutral)
        #expect(EventSymbol.sleep.systemName == "moon.fill")
        #expect(EventSymbol.wake.systemName == "sun.max.fill")
        #expect(EventSymbol.lock.systemName == "lock.fill")
    }

    @Test func eventListShowsTheLastRowsNewestLast() {
        let rows = EventLines.rows((1...12).map { "14:0\($0 % 10) Sleep \($0)" }.joined(separator: "\n"))
        #expect(rows.count == 12)
        let v = EventListGeometry.visible(rows, limit: 8)
        #expect(v.shown.count == 8)
        #expect(v.hidden == 4)
        #expect(v.shown.last == rows.last, "newest stays last")
        #expect(v.shown.first == rows[4])
        let all = EventListGeometry.visible(Array(rows.prefix(3)), limit: 8)
        #expect(all.hidden == 0 && all.shown.count == 3)
        #expect(EventListGeometry.levelFraction(12.5) == 0.125)
        #expect(EventListGeometry.levelFraction(340) == 1)
        #expect(EventListGeometry.levelFraction(-3) == 0)
        #expect(EventListGeometry.levelFraction(.nan) == 0)
    }

    @Test func topRowsKeepTheirPercentage() throws {
        let rows = EventLines.rows("WindowServer 12.3% · Safari 4%")
        #expect(rows.count == 2)
        #expect(rows[0].percent == 12.3)
        #expect(rows[0].text == "WindowServer")
        #expect(EventRow.spoken(rows[1]) == "Safari, 4 percent")
        let row = try #require(EventLines.rows("14:02 Sleep").first)
        #expect(EventRow.spoken(row) == "14:02, Sleep")
    }

    // MARK: Memory, uptime, security, formatting

    @Test func pressureLevelWordsAndNumbers() throws {
        #expect(PressureLevel.resolve(.text("Normal"))?.state == .normal)
        #expect(PressureLevel.resolve(.text("Warning"))?.state == .caution)
        #expect(PressureLevel.resolve(.text("Critical"))?.state == .warning)
        #expect(PressureLevel.resolve(.number(4))?.state == .warning)
        #expect(PressureLevel.resolve(.number(2))?.word == "Warning")
        #expect(PressureLevel.resolve(.text("mystery")) == nil)
        #expect(PressureLevel.resolve(nil) == nil)
    }

    @Test func compositionSharesNeverOverflow() {
        let shares = CompositionGeometry.fractions([4, 2, 1, 1], total: 16)
        #expect(shares == [0.25, 0.125, 0.0625, 0.0625])
        let over = CompositionGeometry.fractions([10, 10], total: 8)
        #expect(over == [0.5, 0.5], "parts above the total use their own sum")
        #expect(CompositionGeometry.fractions([4, 4], total: nil) == [0.5, 0.5])
        #expect(CompositionGeometry.fractions([-1, .nan], total: 10) == [0, 0])
        #expect(CompositionGeometry.fractions([], total: 10).isEmpty)
    }

    @Test func uptimeShareAndSpans() {
        #expect(UptimeGeometry.awakeFraction(uptime: 1000, awake: 250) == 0.25)
        #expect(UptimeGeometry.awakeFraction(uptime: 1000, awake: 5000) == 1)
        #expect(UptimeGeometry.awakeFraction(uptime: 0, awake: 10) == nil)
        #expect(UptimeGeometry.awakeFraction(uptime: 100, awake: nil) == nil)
        #expect(HeroFormat.span(30) == "Under 1 min")
        #expect(HeroFormat.span(12 * 60) == "12 min")
        #expect(HeroFormat.span(3 * 3600 + 12 * 60) == "3 h 12 min")
        #expect(HeroFormat.span(2 * 86_400 + 4 * 3600 + 59) == "2 d 4 h")
        #expect(HeroFormat.span(.nan) == "--")
    }

    @Test func securityVerdictsAreTolerant() {
        func v(_ id: MetricID, _ value: MetricValue?) -> SecurityPosture.Verdict { SecurityPosture.verdict(id: id, value: value) }
        #expect(v("security.sip", .text("Enabled")) == .good)
        #expect(v("security.sip", .text("Disabled")) == .bad)
        #expect(v("security.sip", .text("Enabled (custom configuration)")) == .attention)
        #expect(v("security.fileVault", .text("On")) == .good)
        #expect(v("security.fileVault", .text("Off")) == .bad)
        #expect(v("security.fileVault", .text("On (encryption in progress)")) == .good)
        #expect(v("security.gatekeeper", .flag(false)) == .bad)
        #expect(v("security.firewall", .text("Off")) == .attention, "off is a caution for the firewall")
        #expect(v("security.firewall", .text("On (block all incoming)")) == .good)
        #expect(v("security.firewallStealth", .flag(true)) == .good)
        #expect(v("security.timeMachine", .text("Not configured")) == .attention)
        #expect(v("security.timeMachine", .text("2 destinations")) == .good)
        #expect(v("security.secureBoot", .text("Full Security")) == .good)
        #expect(v("security.secureBoot", .text("Reduced Security")) == .attention)
        #expect(v("security.xprotectVersion", .text("Version 5377")) == .neutral)
        #expect(v("security.sip", .text("something odd")) == .neutral)
        #expect(v("security.sip", nil) == .neutral)
        #expect(SecurityPosture.state(.good) == .normal)
        #expect(SecurityPosture.state(.attention) == .caution)
        #expect(SecurityPosture.state(.bad) == .warning)
        #expect(SecurityPosture.state(.neutral) == nil)
    }

    @Test func spokenValuesSpellOutThePrefix() {
        let rate = Catalog.descriptor("network.down", .bytesPerSecond, digits: 1)
        let a = HeroFormat.spokenParts(3_400_000, rate)
        #expect(a.value == "3.40" && a.unit == "megabytes per second")
        let gb = HeroFormat.spokenParts(16_000_000_000, Catalog.descriptor("memory.total", .bytes, digits: 0))
        #expect(gb.value == "16.0" && gb.unit == "gigabytes")
        let dbm = HeroFormat.spokenParts(-61, Catalog.descriptor("wifi.rssi", .dBm, digits: 0))
        #expect(dbm.unit == "decibel milliwatts")
        #expect(HeroFormat.spokenParts(.nan, rate).value == "no reading")
        #expect(HeroFormat.levelRange(Catalog.descriptor("a.b", .percent)) == 0...100)
        #expect(HeroFormat.levelRange(Catalog.descriptor("a.b", .ratio)) == 0...1)
        #expect(HeroFormat.percent(0.5, Catalog.descriptor("a.b", .ratio)) == 50)
        #expect(HeroFormat.percent(62, Catalog.descriptor("a.b", .percent, range: 0...100)) == 62)
    }

    @Test func flowRowWrapsAtTheWidth() {
        let sizes = [CGSize(width: 40, height: 10), CGSize(width: 40, height: 12), CGSize(width: 40, height: 10)]
        let one = FlowRow.arrange(sizes, width: 200, spacing: 10, lineSpacing: 4)
        #expect(one.positions.map(\.x) == [0, 50, 100])
        #expect(one.size == CGSize(width: 140, height: 12))
        let wrapped = FlowRow.arrange(sizes, width: 100, spacing: 10, lineSpacing: 4)
        #expect(wrapped.positions[2] == CGPoint(x: 0, y: 16))
        #expect(wrapped.size.height == 26)
        #expect(FlowRow.arrange([], width: 100, spacing: 10, lineSpacing: 4).size == .zero)
        #expect(FlowRow.arrange(sizes, width: nil, spacing: 10, lineSpacing: 4).positions.count == 3)
    }
}

// MARK: - Render smoke tests

/// Hosts the new views and the page heroes offscreen. Needs a window server, so it is skipped on
/// CI runners. Increased contrast cannot be injected (the environment value is read-only), so
/// that path is exercised by the kit's own drawing code only.
@MainActor @Suite struct SecondaryHeroRenderTests {

    // MARK: Hosting

    func draw<V: View>(_ view: V, dark: Bool, width: CGFloat = 520, height: CGFloat = 420) throws -> NSBitmapImageRep {
        let root = view.padding(12).frame(width: width, height: height, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    func distinctColours(_ rep: NSBitmapImageRep) -> Int {
        var seen = Set<UInt32>()
        for y in stride(from: 0, to: rep.pixelsHigh, by: 3) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 3) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                seen.insert(UInt32(c.redComponent * 255) << 16 | UInt32(c.greenComponent * 255) << 8 | UInt32(c.blueComponent * 255))
            }
        }
        return seen.count
    }

    /// Draws in light and dark and expects ink in both.
    func expectDrawn<V: View>(_ view: V, minimum: Int = 6, _ name: String, width: CGFloat = 520, height: CGFloat = 420) async throws {
        for dark in [false, true] {
            let n = distinctColours(try draw(view, dark: dark, width: width, height: height))
            #expect(n >= minimum, "\(name) drew \(n) colours (dark: \(dark))")
            await Task.yield()
        }
    }

    // MARK: Fixtures

    /// Samples ending now, `count` seconds apart one second, following `f`.
    func samples(_ count: Int = 60, _ f: (Int) -> Double) -> [MetricSample] {
        let now = Date()
        return (0..<count).map { MetricSample(date: now.addingTimeInterval(Double($0 - count + 1) * 10), value: f($0)) }
    }

    func wave(_ count: Int = 60, base: Double, amplitude: Double) -> [MetricSample] {
        samples(count) { base + amplitude * (1 + sin(Double($0) / 4)) / 2 }
    }

    func makeModel(_ h: Harness) -> TelemetryModel {
        let hub = h.hub
        let provider: @MainActor () -> any SensorHubProviding = { hub }
        return TelemetryModel(
            sampler: TelemetrySampler(hub: provider),
            network: NetworkTestModel(runner: FakeRunner(.hang), hub: provider, confirm: h.confirm, activities: h.activities),
            advisor: ChargeTracker(hub: provider, settings: h.settings, activities: h.activities, openBatterySettings: {}),
            settings: h.settings, pasteboard: RecordingPasteboard(), displayModes: FakeDisplayModes(),
            spec: { SpecCardData.build(hub: hub) })
    }

    /// Descriptors for every hero ID of a category, with the units and thresholds the probes use.
    func catalog(for category: MetricCategory) -> [MetricDescriptor] {
        TelemetryLayout.heroIDs(for: .category(category)).map { id in
            switch id.rawValue {
            case "network.down", "network.up", "storage.read", "storage.write": Catalog.descriptor(id, .bytesPerSecond, digits: 1)
            case "network.totalDown", "network.totalUp", "storage.totalRead", "storage.totalWritten", "storage.total",
                 "storage.available", "storage.availableImportant", "memory.app", "memory.wired", "memory.compressed",
                 "memory.cached", "memory.free", "memory.total", "memory.swapUsed", "memory.swapTotal":
                Catalog.descriptor(id, .bytes, digits: 1)
            case "storage.latency": Catalog.descriptor(id, .none, digits: 1)
            case "memory.pressure": Catalog.descriptor(id, .percent, digits: 0, range: 0...100, warnAbove: 60, criticalAbove: 80)
            case "wifi.rssi", "wifi.noise": Catalog.descriptor(id, .dBm, digits: 0)
            case "wifi.snr": Catalog.descriptor(id, .decibels, digits: 0)
            case "wifi.txRate": Catalog.descriptor(id, .megabitsPerSecond, digits: 0)
            case "display.nits", "display.nitsCap": Catalog.descriptor(id, .nits, digits: 0)
            case "display.brightness", "keyboard.backlight", "audio.output.volume", "audio.input.gain":
                Catalog.descriptor(id, .percent, digits: 0, range: 0...100)
            case "display.ambientLux": Catalog.descriptor(id, .lux, digits: 0)
            case "display.edrHeadroom", "display.edrPotential": Catalog.descriptor(id, .ratio, digits: 1)
            case "lid.angle": Catalog.descriptor(id, .degrees, digits: 0)
            case "system.uptime", "system.awakeTime": Catalog.descriptor(id, .seconds, digits: 0)
            case "audio.output.volumeDB", "audio.input.gainDB": Catalog.descriptor(id, .decibels, digits: 1)
            case "wifi.phyMode", "wifi.band", "wifi.channel", "wifi.width", "wifi.security", "memory.pressureLevel",
                 "system.sleepLog", "bluetooth.connectEvents", "audio.clients",
                 "security.sip", "security.fileVault", "security.gatekeeper", "security.firewall", "security.firewallStealth",
                 "security.xprotectVersion", "security.secureBoot", "security.timeMachine",
                 "lid.closed", "keyboard.backlightAuto", "display.autoBrightness", "display.trueTone", "display.nightShift",
                 "audio.output.muted", "audio.input.muted":
                Catalog.descriptor(id, .none, history: false, source: .commandLine("/usr/bin/\(id.rawValue.split(separator: ".").last ?? "x") status"))
            default: Catalog.descriptor(id, .none)
            }
        }
    }

    /// The values the fixture publishes: numbers with a history, text and flags once.
    func publish(_ h: Harness, _ ids: [MetricID]) {
        let now = Date()
        func series(_ id: MetricID, _ base: Double, _ amplitude: Double) {
            for i in 0..<40 {
                h.hub.publish(id, .number(base + amplitude * (1 + sin(Double(i) / 4)) / 2), date: now.addingTimeInterval(Double(i - 39) * 10))
            }
        }
        let numbers: [String: (Double, Double)] = [
            "network.down": (200_000, 3_000_000), "network.up": (40_000, 400_000), "network.totalDown": (4.1e9, 0),
            "network.totalUp": (6.4e8, 0), "storage.read": (1e6, 9e7), "storage.write": (2e5, 3e7), "storage.latency": (0.4, 0.1),
            "storage.totalRead": (3.1e12, 0), "storage.totalWritten": (2.2e12, 0), "storage.total": (494e9, 0),
            "storage.available": (172e9, 0), "storage.availableImportant": (220e9, 0),
            "memory.app": (6e9, 0), "memory.wired": (2.5e9, 0), "memory.compressed": (1.5e9, 0), "memory.cached": (4e9, 0),
            "memory.free": (2e9, 0), "memory.total": (16e9, 0), "memory.pressure": (30, 35), "memory.swapUsed": (1.2e9, 0),
            "memory.swapTotal": (4e9, 0), "wifi.rssi": (-72, 12), "wifi.noise": (-95, 2), "wifi.snr": (30, 4),
            "wifi.txRate": (866, 0), "display.nits": (180, 40), "display.nitsCap": (1000, 0), "display.brightness": (62, 0),
            "display.ambientLux": (320, 0), "display.edrHeadroom": (1, 0), "display.edrPotential": (2, 0),
            "lid.angle": (112, 0), "keyboard.backlight": (40, 0), "system.uptime": (190_000, 0), "system.awakeTime": (150_000, 0),
            "audio.output.volume": (55, 0), "audio.output.volumeDB": (-14.5, 0), "audio.input.gain": (70, 0),
            "audio.input.gainDB": (-3, 0),
        ]
        let texts: [String: String] = [
            "wifi.phyMode": "802.11ax", "wifi.band": "5 GHz", "wifi.channel": "44", "wifi.width": "80 MHz", "wifi.security": "WPA3 Personal",
            "memory.pressureLevel": "Normal", "system.sleepLog": "14:02 Sleep (clamshell)\n14:40 Wake: lid open\n15:10 Screen locked",
            "bluetooth.connectEvents": "09:12 Magic Keyboard connected\n09:50 AirPods disconnected",
            "audio.clients": "Zoom\nSafari",
            "security.sip": "Enabled", "security.fileVault": "On", "security.gatekeeper": "Enabled", "security.firewall": "Off",
            "security.firewallStealth": "Off", "security.xprotectVersion": "Version 5377", "security.secureBoot": "Full Security",
            "security.timeMachine": "Not configured",
        ]
        let flags: [String: Bool] = [
            "lid.closed": false, "keyboard.backlightAuto": true, "display.autoBrightness": true, "display.trueTone": true,
            "display.nightShift": false, "audio.output.muted": false, "audio.input.muted": true,
        ]
        for id in ids {
            if let (base, amp) = numbers[id.rawValue] {
                if amp > 0 { series(id, base, amp) } else { h.hub.publish(id, .number(base), date: now) }
            } else if let text = texts[id.rawValue] {
                h.hub.publish(id, .text(text), date: now)
            } else if let on = flags[id.rawValue] {
                h.hub.publish(id, .flag(on), date: now)
            }
        }
    }

    func heroModel(_ category: MetricCategory, withData: Bool, drop: Set<MetricID> = []) -> (TelemetryModel, Harness) {
        let all = catalog(for: category)
        let h = Harness(catalog: withData ? all.filter { !drop.contains($0.id) } : [])
        if withData { publish(h, all.map(\.id).filter { !drop.contains($0) }) }
        let model = makeModel(h)
        model.open()
        model.select(page: .category(category))
        return (model, h)
    }

    // MARK: Kit views

    @Test(.disabled(if: RenderSmokeTests.onCI, "needs a window server"))
    func mirrorTrendDrawsWithAndWithoutSeries() async throws {
        let down = wave(base: 100_000, amplitude: 4_000_000), up = wave(base: 10_000, amplitude: 300_000)
        func readout(_ id: MetricID, _ label: String, _ symbol: String?) -> MirrorTrend.Readout {
            .init(id: id, label: label, value: "3.2 MB/s", spoken: label, symbol: symbol)
        }
        let full = MirrorTrend(first: down, second: up, unit: .bytesPerSecond,
                               firstReadout: readout("network.down", "Download", "arrow.down"),
                               secondReadout: readout("network.up", "Upload", "arrow.up"),
                               totals: [readout("network.totalDown", "Downloaded", nil)],
                               extra: readout("storage.latency", "Latency", nil), minimumCeiling: 1000, selected: "network.up")
        try await expectDrawn(full, "MirrorTrend", height: 220)
        try await expectDrawn(MirrorTrend(first: [], second: [], unit: .bytesPerSecond), minimum: 1, "empty MirrorTrend", height: 220)
        try await expectDrawn(MirrorTrend(first: Array(down.prefix(1)), second: [], unit: .bytesPerSecond), minimum: 1, "one-sample MirrorTrend", height: 220)
    }

    @Test(.disabled(if: RenderSmokeTests.onCI, "needs a window server"))
    func signalCardDrawsWithAndWithoutParts() async throws {
        let facts: [SignalCard.Fact] = [.init(id: "wifi.phyMode", text: "802.11ax", spoken: "Wi-Fi standard, 802.11ax"),
                                        .init(id: "wifi.channel", text: "ch 44", spoken: "Channel 44")]
        let full = SignalCard(rssi: -72, noise: -95, snr: 23, rssiSamples: wave(base: -80, amplitude: 14),
                              noiseSamples: wave(base: -96, amplitude: 3), facts: facts, channel: 44, band: .ghz5,
                              widthMHz: 80, selected: "wifi.noise")
        try await expectDrawn(full, "SignalCard", height: 300)
        try await expectDrawn(SignalCard(rssi: -85, facts: [], channel: 6, band: nil, widthMHz: nil), "weak SignalCard", height: 300)
        try await expectDrawn(SignalCard(), minimum: 1, "empty SignalCard", height: 300)
    }

    @Test(.disabled(if: RenderSmokeTests.onCI, "needs a window server"))
    func luminanceScaleDrawsWithAndWithoutParts() async throws {
        let chips: [LuminanceScale.Chip] = [.init(id: "display.autoBrightness", label: "Auto-brightness", on: true),
                                            .init(id: "display.trueTone", label: "True Tone", on: false)]
        let full = LuminanceScale(nits: 180, nitsCap: 1000, brightnessPercent: 62, estimated: true, ambientLux: 320,
                                  edrHeadroom: 1, edrPotential: 2, chips: chips, selected: "display.ambientLux")
        try await expectDrawn(full, "LuminanceScale", width: 640, height: 260)
        try await expectDrawn(LuminanceScale(nits: 90), "nits-only LuminanceScale", width: 640, height: 260)
        try await expectDrawn(LuminanceScale(), minimum: 1, "empty LuminanceScale", width: 640, height: 260)
    }

    @Test(.disabled(if: RenderSmokeTests.onCI, "needs a window server"))
    func lidViewDrawsEveryPose() async throws {
        try await expectDrawn(LidView(angle: 112, closed: false, selected: "lid.angle"), "open lid", height: 160)
        try await expectDrawn(LidView(angle: 0, closed: true), "closed lid", height: 160)
        try await expectDrawn(LidView(angle: nil, closed: false), "open lid without angle", height: 160)
        try await expectDrawn(LidView(angle: nil, closed: true), "closed lid without angle", height: 160)
        try await expectDrawn(LidView(angle: nil, closed: nil), minimum: 1, "empty LidView", height: 160)
    }

    @Test(.disabled(if: RenderSmokeTests.onCI, "needs a window server"))
    func eventListDrawsRowsAndLevels() async throws {
        let log = EventLines.rows((1...12).map { "14:\(10 + $0) \($0 % 3 == 0 ? "Wake" : "Sleep")" }.joined(separator: "\n"))
        try await expectDrawn(EventList(rows: log), "EventList", height: 300)
        try await expectDrawn(EventList(rows: EventLines.rows("WindowServer 12.3% · Safari 4% · kernel_task 140%")), "top rows", height: 140)
        try await expectDrawn(EventList(rows: []), minimum: 2, "empty EventList", height: 80)
        try await expectDrawn(EventList(rows: [], emptyText: nil), minimum: 1, "silent empty EventList", height: 80)
    }

    // MARK: Page heroes

    @Test(.disabled(if: RenderSmokeTests.onCI, "needs a window server"))
    func everySecondaryHeroDrawsWithData() async throws {
        let categories: [MetricCategory] = [.memory, .storage, .connectivity, .display, .input, .system, .security, .peripherals, .audioCapture]
        for category in categories {
            let (model, _) = heroModel(category, withData: true)
            try await expectDrawn(SecondaryPageHero(model: model), minimum: 8, "\(category) hero", width: 760, height: 900)
            // Selecting one of the hero's own metrics draws the accent ring without trouble.
            if let first = TelemetryLayout.claimed(by: .category(category)).sorted().first(where: { model.sampler.model(for: $0) != nil }) {
                model.select(first)
                try await expectDrawn(SecondaryPageHero(model: model), minimum: 8, "\(category) hero selecting \(first)", width: 760, height: 900)
            }
            model.shutDown()
        }
    }

    @Test(.disabled(if: RenderSmokeTests.onCI, "needs a window server"))
    func heroesWithoutAnyMetricDrawNothingOfTheirOwn() async throws {
        // Pages whose hero is only its own metrics: nothing at all is drawn without them.
        let silent: [MetricCategory] = [.memory, .storage, .input, .security, .peripherals, .audioCapture]
        for category in silent {
            let (model, _) = heroModel(category, withData: false)
            for dark in [false, true] {
                let n = distinctColours(try draw(SecondaryPageHero(model: model), dark: dark, width: 760, height: 400))
                #expect(n <= 2, "\(category) hero drew \(n) colours with no metrics (dark: \(dark))")
            }
            model.shutDown()
            await Task.yield()
        }
        // The Network, Display and System heroes still carry their existing action cards.
        for category in [MetricCategory.connectivity, .display, .system] {
            let (model, _) = heroModel(category, withData: false)
            try await expectDrawn(SecondaryPageHero(model: model), minimum: 3, "\(category) hero without metrics", width: 760, height: 900)
            model.shutDown()
        }
    }

    @Test(.disabled(if: RenderSmokeTests.onCI, "needs a window server"))
    func heroesDegradeWhenOnlySomeMetricsExist() async throws {
        let cases: [(MetricCategory, Set<MetricID>)] = [
            (.memory, ["memory.pressure", "memory.pressureLevel", "memory.swapTotal", "memory.total", "memory.free"]),
            (.storage, ["storage.total", "storage.read", "storage.latency", "storage.totalRead"]),
            (.connectivity, ["wifi.rssi", "wifi.noise", "wifi.snr", "network.down", "wifi.channel", "wifi.width", "wifi.band"]),
            (.display, ["display.nits", "display.nitsCap", "display.ambientLux", "display.trueTone"]),
            (.input, ["lid.angle", "keyboard.backlight"]),
            (.system, ["system.uptime", "system.sleepLog"]),
            (.security, ["security.sip", "security.secureBoot", "security.timeMachine"]),
            (.audioCapture, ["audio.output.volume", "audio.input.muted"]),
        ]
        for (category, drop) in cases {
            let (model, _) = heroModel(category, withData: true, drop: drop)
            try await expectDrawn(SecondaryPageHero(model: model), minimum: 3, "\(category) hero missing some metrics", width: 760, height: 900)
            model.shutDown()
        }
    }

    @Test(.disabled(if: RenderSmokeTests.onCI, "needs a window server"))
    func otherCategoriesAreNotDrawnHere() throws {
        let (model, _) = heroModel(.power, withData: false)
        for dark in [false, true] {
            #expect(distinctColours(try draw(SecondaryPageHero(model: model), dark: dark, width: 400, height: 200)) <= 2)
        }
        model.shutDown()
    }
}
