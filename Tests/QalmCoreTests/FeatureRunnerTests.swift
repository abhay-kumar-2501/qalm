import AppKit
import Foundation
import SwiftUI
import Testing
@testable import QalmCore

private struct StubSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}


@MainActor class RecordingFeature: FeatureModule {
    class var id: FeatureID { .telemetry }
    let context: AppContext
    var name = "feature"
    var events: [String] = []
    private(set) var hubAtStart: (any SensorHubProviding)?
    private var provider: StubProvider?

    required init(context: AppContext) {
        self.context = context
    }

    convenience init(context: AppContext, name: String) {
        self.init(context: context)
        self.name = name
    }

    func start() {
        events.append("start")
        hubAtStart = context.sensors
        provider = StubProvider(id: "\(name).provider")
    }

    func stop() {
        events.append("stop")
        provider = nil
    }

    var commandProviders: [any CommandProvider] { provider.map { [$0] } ?? [] }
    func makeSettingsView() -> AnyView? { nil }
    func menuItems() -> [NSMenuItem] { [] }
}

final class TelemetryLike: RecordingFeature { override class var id: FeatureID { .telemetry } }
final class ScaleLike: RecordingFeature { override class var id: FeatureID { .scale } }
final class ClipboardLike: RecordingFeature { override class var id: FeatureID { .clipboard } }

@MainActor final class StubProvider: CommandProvider {
    let id: String
    let feature: FeatureID = .launcher
    init(id: String) { self.id = id }
    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> { AsyncStream { $0.finish() } }
}

@MainActor final class RecordingBar: CommandBarHosting {
    var registered: [String] = []
    func register(_ provider: any CommandProvider) { registered.append(provider.id) }
    func unregister(providerID: String) { registered.removeAll { $0 == providerID } }
    func show(prefill: String?) {}
    func hide() {}
    var isVisible: Bool { false }
}

@MainActor @Suite struct FeatureRunnerTests {
    func makeContext() -> AppContext {
        let settings = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
        return AppContext(hotkeys: HotkeyCenter(settings: settings, systemShortcuts: FakeSystemShortcuts(),
                                                registrar: FakeRegistrar(), observeWorkspace: false),
                          settings: settings, secrets: StubSecrets(), permissions: PermissionCenter(),
                          commandBar: RecordingBar(), confirm: ConfirmationPresenter(),
                          keystrokes: KeystrokePoster(), pasteboardGuard: PasteboardGuard(),
                          fileSearch: FileSearch(), power: PowerState(), log: Log(), settingsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("qalm-test-\(UUID().uuidString)", isDirectory: true))
    }

    @Test func aFeatureHasASettingsPaneByDefaultWithoutBuildingIt() {
        // Settings lists panes with `hasSettingsView`; it must not need to build the view.
        #expect(TelemetryLike(context: makeContext()).hasSettingsView)
    }

    @Test func providersAreRegisteredAfterStartAndRemovedOnStop() {
        let context = makeContext()
        let scale = ScaleLike(context: context, name: "scale")
        let bar = RecordingBar()
        let runner = FeatureRunner(modules: [scale], commandBar: bar)
        runner.setEnabled(scale, true)
        // The provider only exists once the feature started; it must still be registered.
        #expect(bar.registered == ["scale.provider"])
        #expect(runner.runningIDs == [.scale])
        runner.setEnabled(scale, true)
        #expect(scale.events == ["start"])
        runner.setEnabled(scale, false)
        #expect(bar.registered.isEmpty)
        #expect(runner.runningIDs.isEmpty)
        #expect(scale.events == ["start", "stop"])
    }

    @Test func hubSwapRestartsOnlyRunningSensorConsumersAroundTheChange() {
        let context = makeContext()
        let telemetry = TelemetryLike(context: context, name: "telemetry")
        let scale = ScaleLike(context: context, name: "scale")
        let clipboard = ClipboardLike(context: context, name: "clipboard")
        let bar = RecordingBar()
        let runner = FeatureRunner(modules: [telemetry, scale, clipboard], commandBar: bar)
        runner.setEnabled(telemetry, true)
        runner.setEnabled(clipboard, true)
        let oldHub = context.sensors
        #expect(telemetry.hubAtStart === oldHub)

        let newHub = FakeSensorHub()
        var stoppedBeforeSwap = false
        let restarted = runner.restart(FeatureRunner.sensorConsumers) {
            stoppedBeforeSwap = telemetry.events.last == "stop"
            context.sensors = newHub
        }
        #expect(stoppedBeforeSwap)
        #expect(restarted.map { type(of: $0).id } == [.telemetry])
        #expect(telemetry.events == ["start", "stop", "start"])
        #expect(telemetry.hubAtStart === newHub)
        // Not running: stays stopped. Not a consumer: untouched.
        #expect(scale.events.isEmpty)
        #expect(clipboard.events == ["start"])
        #expect(bar.registered.sorted() == ["clipboard.provider", "telemetry.provider"])
    }

    @Test func sensorConsumersAreTheFeaturesThatHoldTheHub() {
        #expect(FeatureRunner.sensorConsumers == [.island, .telemetry, .scale, .automations])
        #expect(!FeatureRunner.sensorConsumers.contains(.sensors))
        // Restarting Control would drop keep-awake, dimming and the mic mute; it re-subscribes itself.
        #expect(!FeatureRunner.sensorConsumers.contains(.control))
    }

    @Test func stopAllStopsEverything() {
        let context = makeContext()
        let a = TelemetryLike(context: context, name: "a")
        let b = ClipboardLike(context: context, name: "b")
        let runner = FeatureRunner(modules: [a, b], commandBar: RecordingBar())
        runner.setEnabled(a, true)
        runner.setEnabled(b, true)
        runner.stopAll()
        #expect(runner.runningModules.isEmpty)
        #expect(a.events == ["start", "stop"] && b.events == ["start", "stop"])
    }
}

