import AppKit
import QalmCore
import Testing
@testable import QalmControl

struct DimmingMathTests {
    @Test func factorRunsFromOneToTheFloor() {
        #expect(DimmingFeature.factor(percent: 0) == 1.0)
        #expect(DimmingFeature.factor(percent: 100) == DimmingFeature.floor)
        #expect(abs(DimmingFeature.factor(percent: 60) - 0.49) < 1e-9)
        #expect(DimmingFeature.factor(percent: 500) == DimmingFeature.floor)   // clamped: never darker
        #expect(DimmingFeature.factor(percent: -20) == 1.0)
        #expect(DimmingFeature.floor == 0.15)
        for p in 0...100 { #expect(DimmingFeature.factor(percent: p) >= 0.15) }
    }

    @Test func stepsAndClamping() {
        #expect(DimmingFeature.stepped(0, darker: true) == 10)
        #expect(DimmingFeature.stepped(95, darker: true) == 100)
        #expect(DimmingFeature.stepped(5, darker: false) == 0)
        #expect(DimmingFeature.clamp(130) == 100)
    }

    @Test func parsing() {
        #expect(DimmingFeature.parse(arguments: "60")! == (DimAction.set(60), nil))
        #expect(DimmingFeature.parse(arguments: "60%")! == (DimAction.set(60), nil))
        #expect(DimmingFeature.parse(arguments: "down")! == (DimAction.darker, nil))
        #expect(DimmingFeature.parse(arguments: "up")! == (DimAction.brighter, nil))
        #expect(DimmingFeature.parse(arguments: "off")! == (DimAction.off, nil))
        #expect(DimmingFeature.parse(arguments: "0")! == (DimAction.off, nil))
        #expect(DimmingFeature.parse(arguments: "")! == (DimAction.prompt, nil))
        #expect(DimmingFeature.parse(arguments: "40 lg")! == (DimAction.set(40), "lg"))
        #expect(DimmingFeature.parse(arguments: "101") == nil)
        #expect(DimmingFeature.parse(arguments: "lots") == nil)
    }
}

@MainActor struct DimmingControllerTests {
    @MainActor struct Rig {
        let gamma = FakeGamma()
        let activities = RecordingActivities()
        let center = NotificationCenter()
        let workspace = NotificationCenter()
        let controller: DimmingController
        init() {
            controller = DimmingController(gamma: gamma, activities: activities, center: center, workspaceCenter: workspace)
        }
        var builtIn: DimDisplay { gamma.displayList[0] }
        var external: DimDisplay { gamma.displayList[1] }
    }

    @Test func dimsOneDisplayAndPostsTheLamp() {
        let rig = Rig()
        #expect(rig.controller.set(60, on: rig.builtIn) == .done("Built-in Display dimmed 60%"))
        #expect(abs((rig.gamma.factors[1] ?? 0) - 0.49) < 1e-9)
        #expect(rig.gamma.factors[2] == nil)
        let activity = rig.activities.current.first
        #expect(activity?.id == "control.dim")
        #expect(activity?.kind == .brightness)
        #expect(activity?.lifetime == .ongoing)
        #expect(activity?.readout == .text("DIM 60%"))
        #expect(rig.controller.observerCount == 3)
    }

    @Test func offRestoresColorSyncAndKeepsOtherDisplays() {
        let rig = Rig()
        _ = rig.controller.set(60, on: rig.builtIn)
        _ = rig.controller.set(30, on: rig.external)
        rig.controller.off(rig.builtIn)
        #expect(rig.gamma.restoreCount == 1)
        #expect(rig.gamma.factors[1] == nil)
        #expect(rig.gamma.factors[2] != nil)            // put back after the global restore
        #expect(rig.controller.isDimmed)
        rig.controller.off()
        #expect(rig.gamma.factors.isEmpty)
        #expect(!rig.controller.isDimmed)
        #expect(!rig.activities.isLive("control.dim"))
        #expect(rig.controller.observerCount == 0)
    }

    @Test func zeroMeansOff() {
        let rig = Rig()
        _ = rig.controller.set(50, on: rig.builtIn)
        _ = rig.controller.set(0, on: rig.builtIn)
        #expect(!rig.controller.isDimmed)
        #expect(rig.gamma.factors.isEmpty)
    }

    @Test func steppingGoesDarkerAndBrighter() {
        let rig = Rig()
        _ = rig.controller.step(darker: true, on: rig.builtIn)
        _ = rig.controller.step(darker: true, on: rig.builtIn)
        #expect(rig.controller.level(of: 1) == 20)
        _ = rig.controller.step(darker: false, on: rig.builtIn)
        _ = rig.controller.step(darker: false, on: rig.builtIn)
        #expect(!rig.controller.isDimmed)
    }

    @Test func reappliesAfterScreenChangeAndWake() {
        let rig = Rig()
        _ = rig.controller.set(40, on: rig.builtIn)
        rig.gamma.reset()                                        // the window server resets gamma
        rig.center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(rig.gamma.factors[1] == DimmingFeature.factor(percent: 40))
        rig.gamma.reset()
        rig.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(rig.gamma.factors[1] == DimmingFeature.factor(percent: 40))
    }

    @Test func noReapplyWorkWhileUndimmed() {
        let rig = Rig()
        rig.center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(rig.gamma.applyCount == 0)
        #expect(rig.controller.observerCount == 0)
    }

    @Test func stopRestoresGammaAndDropsEverything() {
        let rig = Rig()
        _ = rig.controller.set(70, on: rig.external)
        rig.controller.stop()
        #expect(rig.gamma.restoreCount == 1)
        #expect(rig.gamma.factors.isEmpty)
        #expect(!rig.activities.isLive("control.dim"))
        #expect(rig.controller.observerCount == 0)
        rig.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(rig.gamma.factors.isEmpty)
    }

    @Test func resolvesDisplays() {
        let rig = Rig()
        #expect(rig.controller.resolve(nil)?.id == 1)
        rig.gamma.pointer = 2
        #expect(rig.controller.resolve(nil)?.id == 2)
        #expect(rig.controller.resolve("main")?.id == 1)
        #expect(rig.controller.resolve("lg")?.id == 2)
        #expect(rig.controller.resolve("2")?.id == 2)
        #expect(rig.controller.resolve("nope") == nil)
        rig.gamma.pointer = nil
        #expect(rig.controller.resolve(nil)?.id == 1)
    }

    @Test func failedApplyStoresNothing() {
        let rig = Rig()
        rig.gamma.refuse = true
        if case .failed = rig.controller.set(50, on: rig.builtIn) {} else { Issue.record("expected failure") }
        #expect(!rig.controller.isDimmed)
        #expect(rig.activities.posted.isEmpty)
    }
}

@MainActor struct DimProviderTests {
    @Test func rows() async throws {
        let h = ControlHarness()
        let provider = h.provider("control.dim")
        let set = try #require(await QalmControlTests.rows(provider, "dim 60").first)
        #expect(set.title == "Dim Built-in Display by 60%")
        #expect(set.subtitle?.contains("saves no power") == true)
        _ = await set.action(h.commandContext())
        #expect(h.feature.dimming.level(of: 1) == 60)
        let down = try #require(await QalmControlTests.rows(provider, "dim down").first)
        #expect(down.title == "Dim Built-in Display by 70%")
        #expect(try #require(await QalmControlTests.rows(provider, "dim 40 lg").first).title == "Dim LG UltraFine by 40%")
        let off = try #require(await QalmControlTests.rows(provider, "dim off").first)
        #expect(off.title == "Dim off")
        _ = await off.action(h.commandContext())
        #expect(!h.feature.dimming.isDimmed)
        #expect(await QalmControlTests.rows(provider, "dim 400").isEmpty)
        let fuzzy = try #require(await QalmControlTests.rows(provider, "dim scr").first)
        #expect(fuzzy.title == "Dim screen")
        #expect(fuzzy.score >= 0.5 && fuzzy.score <= 0.9)
    }

    @Test func verifiedGate() {
        // Open point 19 was verified on this macOS (see DimmingFeature.isVerified).
        #expect(DimmingFeature.isVerified)
        #expect(SettingKey<Bool>.controlDimEnabled.defaultValue == DimmingFeature.isVerified)
    }
}
