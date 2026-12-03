import Foundation
import Testing
@testable import QalmCore

/// Fires scheduled one-shots only when the test says so.
@MainActor final class ManualScheduler: OneShotScheduling {
    private var pending: [(id: Int, seconds: Double, body: @MainActor () -> Void)] = []
    private var next = 0
    var scheduledCount: Int { pending.count }

    func schedule(after seconds: Double, _ body: @escaping @MainActor () -> Void) -> ObservationToken {
        next += 1
        let id = next
        pending.append((id, seconds, body))
        return ObservationToken { [weak self] in
            MainActor.assumeIsolated { self?.pending.removeAll { $0.id == id } }
        }
    }

    func fireAll() {
        let due = pending
        pending = []
        due.forEach { $0.body() }
    }
}

@MainActor @Suite struct ActivityCenterTests {
    func activity(_ id: String, _ lifetime: ActivityLifetime = .ongoing, title: String = "t") -> Activity {
        Activity(id: id, kind: .audio, lifetime: lifetime, glyph: ActivityGlyph(symbol: "speaker.wave.2"), title: title)
    }

    @Test func postWithoutListenerKeepsOngoingOnlyAndSchedulesNothing() {
        let scheduler = ManualScheduler()
        let center = ActivityCenter(scheduler: scheduler)
        center.post(activity("audio.volume", .transient(seconds: 2)))
        center.post(activity("timer.1", .ongoing))
        #expect(center.current.map(\.id) == ["timer.1"])
        #expect(scheduler.scheduledCount == 0)
    }

    @Test func sameIDReplacesInPlaceAndRestartsTheClock() {
        let scheduler = ManualScheduler()
        let center = ActivityCenter(scheduler: scheduler)
        var events: [String] = []
        let token = center.observe { event in
            switch event {
            case .posted(let a): events.append("posted \(a.id) \(a.title)")
            case .ended(let id): events.append("ended \(id)")
            case .expired(let id): events.append("expired \(id)")
            case .surfaceChanged: break
            }
        }
        center.post(activity("a", .ongoing))
        center.post(activity("audio.volume", .transient(seconds: 2), title: "30%"))
        center.post(activity("audio.volume", .transient(seconds: 2), title: "40%"))
        #expect(center.current.map(\.id) == ["a", "audio.volume"])
        #expect(center.current.last?.title == "40%")
        #expect(scheduler.scheduledCount == 1)   // the first clock was cancelled
        scheduler.fireAll()
        #expect(center.current.map(\.id) == ["a"])
        #expect(events == ["posted a t", "posted audio.volume 30%", "posted audio.volume 40%", "expired audio.volume"])
        _ = token
    }

    @Test func anExplicitEndIsEndedAndTheClockIsExpired() {
        let scheduler = ManualScheduler()
        let center = ActivityCenter(scheduler: scheduler)
        var events: [String] = []
        let token = center.observe { event in
            switch event {
            case .ended(let id): events.append("ended \(id)")
            case .expired(let id): events.append("expired \(id)")
            default: break
            }
        }
        center.post(activity("a", .transient(seconds: 2)))
        center.post(activity("b", .transient(seconds: 2)))
        center.end(id: "a")
        scheduler.fireAll()
        #expect(events == ["ended a", "expired b"])
        #expect(center.current.isEmpty)
        _ = token
    }

    @Test func surfacesCountPerKindAndNotifyOnlyOnAFlip() {
        let center = ActivityCenter(scheduler: ManualScheduler())
        center.setSurface("claude.chat", of: .claude, visible: true)   // before anyone listens: kept
        #expect(center.visibleSurfaces == [.claude])
        var events: [String] = []
        let token = center.observe { event in
            if case .surfaceChanged(let kind, let visible) = event { events.append("\(kind.rawValue) \(visible)") }
        }
        center.setSurface("claude.selection", of: .claude, visible: true)
        center.setSurface("claude.chat", of: .claude, visible: false)
        #expect(center.visibleSurfaces == [.claude])
        center.setSurface("claude.selection", of: .claude, visible: false)
        center.setSurface("clipboard.history", of: .clipboard, visible: true)
        center.setSurface("clipboard.history", of: .clipboard, visible: true)
        #expect(center.visibleSurfaces == [.clipboard])
        #expect(events == ["claude false", "clipboard true"])
        _ = token
    }

    @Test func endRemovesAndNotifiesOnce() {
        let center = ActivityCenter(scheduler: ManualScheduler())
        var ended: [String] = []
        let token = center.observe { if case .ended(let id) = $0 { ended.append(id) } }
        center.post(activity("x"))
        center.end(id: "x")
        center.end(id: "x")
        #expect(ended == ["x"])
        #expect(center.current.isEmpty)
        _ = token
    }

    @Test func lastListenerLeavingDropsTransients() {
        let scheduler = ManualScheduler()
        let center = ActivityCenter(scheduler: scheduler)
        var token: ObservationToken? = center.observe { _ in }
        center.post(activity("t", .transient(seconds: 5)))
        center.post(activity("o"))
        #expect(center.observerCount == 1)
        token = nil
        #expect(center.current.map(\.id) == ["o"])
        #expect(scheduler.scheduledCount == 0)
        _ = token
    }

    @Test func actionsAreCappedAtThree() {
        let actions = (1...5).map { i in ActivityAction(id: "\(i)", title: "\(i)", symbol: "circle") {} }
        let a = Activity(id: "x", kind: .timer, lifetime: .ongoing, glyph: ActivityGlyph(symbol: "timer"),
                         title: "x", actions: actions)
        #expect(a.actions.map(\.id) == ["1", "2", "3"])
    }
}

@MainActor @Suite struct VerbRegistryTests {
    let settings = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))

    func verb(_ id: String, _ feature: FeatureID, effect: VerbEffect = .benign,
              parameters: [VerbParameter] = [], result: String = "ok") -> Verb {
        Verb(id: id, title: id, feature: feature, parameters: parameters, effect: effect,
             describe: { _ in "would \(id)" }, run: { _, _ in .done(result) })
    }

    @Test func registerLookUpAndOrder() {
        let registry = VerbRegistry(settings: settings)
        registry.register(verb("control.setVolume", .control))
        registry.register(verb("time.startTimer", .time))
        #expect(registry.all.map(\.id) == ["control.setVolume", "time.startTimer"])
        #expect(registry.verb("control.setVolume")?.feature == .control)
        #expect(registry.verbs(of: .time).map(\.id) == ["time.startTimer"])
    }

    @Test func firstOwnerWinsAndSameFeatureReplaces() async {
        let registry = VerbRegistry(settings: settings)
        registry.register(verb("control.setVolume", .control, result: "first"))
        registry.register(verb("control.setVolume", .automations, result: "hijack"))
        #expect(registry.verb("control.setVolume")?.feature == .control)
        registry.register(verb("control.setVolume", .control, result: "second"))
        #expect(registry.all.count == 1)
        let outcome = await registry.run("control.setVolume", [:], context: VerbContext(initiator: .user))
        #expect(outcome == .done("second"))
    }

    @Test func switchedOffFeatureHidesItsVerbs() async {
        let registry = VerbRegistry(settings: settings)
        registry.register(verb("control.dim", .control))
        var changes = 0
        let token = registry.observe { changes += 1 }
        settings.set(.featureEnabled(.control), false)
        #expect(registry.verb("control.dim") == nil)
        #expect(registry.all.isEmpty)
        #expect(changes >= 1)
        let outcome = await registry.run("control.dim", [:], context: VerbContext(initiator: .automation(ruleID: "r")))
        #expect(outcome == .failed("feature is off"))
        settings.set(.featureEnabled(.control), true)
        #expect(registry.verb("control.dim") != nil)
        _ = token
    }

    @Test func unregisterAllForAFeature() {
        let registry = VerbRegistry(settings: settings)
        registry.register(verb("control.dim", .control))
        registry.register(verb("control.keepAwake", .control))
        registry.register(verb("time.startTimer", .time))
        registry.unregisterAll(for: .control)
        #expect(registry.all.map(\.id) == ["time.startTimer"])
        registry.unregister("time.startTimer")
        #expect(registry.all.isEmpty)
    }

    @Test func parametersAreValidatedBeforeRunning() async {
        let registry = VerbRegistry()
        let ran = Counter()
        registry.register(Verb(
            id: "control.setVolume", title: "Set volume", feature: .control,
            parameters: [VerbParameter(name: "level", title: "Level", kind: .number(0...100)),
                         VerbParameter(name: "device", title: "Device", kind: .text, isRequired: false)],
            effect: .benign, describe: { _ in "" }, run: { _, _ in ran.value += 1; return .done(nil) }))
        let ctx = VerbContext(initiator: .user)
        #expect(await registry.run("control.setVolume", [:], context: ctx) == .failed("Level is required"))
        #expect(await registry.run("control.setVolume", ["level": .number(140)], context: ctx) == .failed("Level: unexpected value"))
        #expect(await registry.run("control.setVolume", ["level": .text("x")], context: ctx) == .failed("Level: unexpected value"))
        #expect(await registry.run("control.setVolume", ["level": .number(30), "x": .flag(true)], context: ctx)
                == .failed("unknown parameter x"))
        #expect(ran.value == 0)
        #expect(await registry.run("control.setVolume", ["level": .number(30)], context: ctx) == .done(nil))
        #expect(ran.value == 1)
    }

    @Test func effectMayRiseWithParameters() {
        let registry = VerbRegistry()
        registry.register(Verb(id: "launcher.runScript", title: "Run script", feature: .launcher,
                               parameters: [VerbParameter(name: "dangerous", title: "Dangerous", kind: .flag)],
                               effect: { $0["dangerous"]?.flag == true ? .destructive : .benign },
                               describe: { _ in "" }, run: { _, _ in .declined }))
        #expect(registry.effect(of: "launcher.runScript", ["dangerous": .flag(false)]) == .benign)
        #expect(registry.effect(of: "launcher.runScript", ["dangerous": .flag(true)]) == .destructive)
        #expect(registry.effect(of: "missing.verb", [:]) == nil)
        #expect(VerbEffect.benign < .destructive && VerbEffect.destructive < .outward)
    }

    @Test func verbValueFitsAndCodes() throws {
        #expect(VerbValue.choice("a").fits(.choice(["a", "b"])))
        #expect(!VerbValue.choice("c").fits(.choice(["a", "b"])))
        #expect(VerbValue.duration(seconds: 600).fits(.duration))
        #expect(!VerbValue.duration(seconds: -1).fits(.duration))
        let values: [String: VerbValue] = ["a": .app(bundleID: "com.apple.Music"), "u": .url(URL(string: "https://x.test")!)]
        let back = try JSONDecoder().decode([String: VerbValue].self, from: JSONEncoder().encode(values))
        #expect(back == values)
    }
}

/// Mutable box for counting from a `@Sendable` main-actor closure.
@MainActor final class Counter { var value = 0 }

@Suite struct IslandIdleGlyphTests {
    @Test func storedStringsFromBeforeMetricsStillDecodeAndMetricsRoundTrip() throws {
        // `island.leftGlyph` / `island.rightGlyph` were stored as the raw values of the Island's enum.
        let old = Data(#"["battery","coreBars","none"]"#.utf8)
        #expect(try JSONDecoder().decode([IslandIdleGlyph].self, from: old) == [.battery, .coreBars, .none])
        let glyphs: [IslandIdleGlyph] = [.coreBars, .metric("thermal.soc.max")]
        let data = try JSONEncoder().encode(glyphs)
        #expect(String(decoding: data, as: UTF8.self) == #"["coreBars","metric:thermal.soc.max"]"#)
        #expect(try JSONDecoder().decode([IslandIdleGlyph].self, from: data) == glyphs)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([IslandIdleGlyph].self, from: Data(#"["metric:"]"#.utf8)) }
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([IslandIdleGlyph].self, from: Data(#"["sparkle"]"#.utf8)) }
        #expect(IslandIdleGlyph.metric("a.b").metric == "a.b" && IslandIdleGlyph.battery.metric == nil)
        #expect(SettingKey<IslandIdleGlyph>.islandRightGlyph.name == "island.rightGlyph")
        #expect(SettingKey<IslandIdleGlyph>.islandRightGlyph.defaultValue == .coreBars)
        #expect(SettingKey<IslandIdleGlyph>.islandLeftGlyph.defaultValue == .battery)
    }
}

@MainActor @Suite struct NavigationTests {
    @MainActor private final class PanesOnly: AppNavigating {
        var panes: [SettingsPane] = []
        func openSettings(_ pane: SettingsPane) { panes.append(pane) }
        func openOnboarding(at step: OnboardingStep) {}
    }

    @Test func theDashboardRouteFallsBackToTheTelemetryPane() {
        let navigator = PanesOnly()
        navigator.openTelemetryDashboard()
        #expect(navigator.panes == [.telemetry])
        let recording = NoAppNavigation()
        recording.openTelemetryDashboard()
        #expect(recording.telemetryDashboardRequests == 1 && recording.settingsRequests.isEmpty)
    }
}

@MainActor struct OneShotToleranceTests {
    @Test func preciseToleranceIsCappedAtHalfASecond() {
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }
        #expect(close(RunLoopScheduler.tolerance(for: 0, .precise), 0.05))
        #expect(close(RunLoopScheduler.tolerance(for: 3, .precise), 0.3))
        #expect(close(RunLoopScheduler.tolerance(for: 60, .precise), 0.5))
        // A 1 h timer used to ring up to 6 minutes late.
        #expect(close(RunLoopScheduler.tolerance(for: 3600, .precise), 0.5))
        #expect(close(RunLoopScheduler.tolerance(for: 86_400, .precise), RunLoopScheduler.maxPreciseTolerance))
    }

    @Test func relaxedToleranceStaysTenPercent() {
        #expect(abs(RunLoopScheduler.tolerance(for: 3600, .relaxed) - 360) < 1e-9)
        #expect(abs(RunLoopScheduler.tolerance(for: 1, .relaxed) - 0.1) < 1e-9)
    }

    @Test func schedulersWithoutAToleranceStillFire() {
        let manual = ManualScheduler()
        let token = manual.schedule(after: 5, tolerance: .precise) {}      // keep it: dropping cancels
        #expect(manual.scheduledCount == 1)
        token.cancel()
    }
}
