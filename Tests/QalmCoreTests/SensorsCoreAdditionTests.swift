import AppKit
import Foundation
import Testing
@testable import QalmCore

@MainActor @Suite struct AppDirectoryTests {
    func makeContext(_ directory: URL? = nil) -> AppContext {
        let settings = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
        let hotkeys = HotkeyCenter(settings: settings, systemShortcuts: FakeSystemShortcuts(),
                                   registrar: FakeRegistrar(), observeWorkspace: false)
        if let directory {
            return AppContext(hotkeys: hotkeys, settings: settings, secrets: NoSecrets(), permissions: PermissionCenter(),
                              commandBar: CommandBarController(), confirm: ConfirmationPresenter(),
                              keystrokes: KeystrokePoster(), pasteboardGuard: PasteboardGuard(),
                              fileSearch: FileSearch(), power: PowerState(), log: Log(), settingsDirectory: directory)
        }
        return AppContext(hotkeys: hotkeys, settings: settings, secrets: NoSecrets(), permissions: PermissionCenter(),
                          commandBar: CommandBarController(), confirm: ConfirmationPresenter(),
                          keystrokes: KeystrokePoster(), pasteboardGuard: PasteboardGuard(),
                          fileSearch: FileSearch(), power: PowerState(), log: Log(),
                          settingsDirectory: makeTempDirectory().appendingPathComponent("qalm", isDirectory: true))
    }

    @Test func liveContextDefaultsToApplicationSupport() {
        // Only AppContext.live may default to the real folder (building one here would touch it).
        #expect(AppContext.liveSettingsDirectory == SettingsStore.defaultDirectory)
    }

    @Test func ensureDirectoryCreatesOwnerOnlyAndIsIdempotent() throws {
        let root = makeTempDirectory().appendingPathComponent("qalm", isDirectory: true)
        let context = makeContext(root)
        let made = try context.ensureDirectory("Sub/Deeper")
        #expect(made == root.appendingPathComponent("Sub/Deeper", isDirectory: true))
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: made.path, isDirectory: &isDirectory) && isDirectory.boolValue)
        for url in [root, made] {
            let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
            #expect(mode?.intValue == 0o700)
        }
        // A second call changes nothing, even after the user loosened the permissions.
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: root.path)
        try context.ensureDirectory()
        let mode = try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o755)
    }

    @Test func ensureDirectoryStaysInsideTheSettingsDirectory() throws {
        let base = makeTempDirectory()
        let root = base.appendingPathComponent("qalm", isDirectory: true)
        let context = makeContext(root)
        for bad in ["..", "../escape", "Sub/../../escape", "/tmp/escape", "~/escape"] {
            #expect(throws: (any Error).self) { try context.ensureDirectory(bad) }
        }
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("escape").path))
        #expect(try context.ensureDirectory("Autopilot/tasks") == root.appendingPathComponent("Autopilot/tasks", isDirectory: true))
        #expect(try context.ensureDirectory("v1..v2") == root.appendingPathComponent("v1..v2", isDirectory: true))
    }

    @Test func ensureDirectoryRefusesAFile() throws {
        let file = makeTempDirectory().appendingPathComponent("plain")
        try Data("x".utf8).write(to: file)
        #expect(throws: (any Error).self) { try FileManager.default.ensureDirectory(at: file) }
    }
}

private struct NoSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

@MainActor @Suite struct SensorHubRequestTests {
    @Test func defaultsOnNoSensorsAreEmpty() async {
        let hub = NoSensors()
        #expect(hub.historyCapacity("cpu.load.total") == 0)
        #expect(hub.history("cpu.load.perCore", element: 0).isEmpty)
        #expect(hub.onDemandRead("system.serial") == nil)
        #expect(await hub.refresh(["cpu.load.total"]).isEmpty)
        #expect(await hub.reveal("system.serial") == nil)
        hub.record([MetricReading(id: "network.quality", value: .number(1))])
    }

    @Test func capacityFollowsTheDescriptor() {
        #expect(MetricHistory.capacity(for: FakeSensorHub.descriptor("a", maxDemand: .fast)) == 2_400)
        #expect(MetricHistory.capacity(for: FakeSensorHub.descriptor("a", maxDemand: .live)) == 720)
        #expect(MetricHistory.capacity(for: FakeSensorHub.descriptor("a", keepsHistory: false)) == 0)
        #expect(MetricHistory.elementID("cpu.load.perCore", 3) == "cpu.load.perCore[3]")
    }

    @Test func fakeKeepsElementHistoryAndScriptsTheRequests() async {
        let hub = FakeSensorHub(catalog: [FakeSensorHub.descriptor("cpu.load.perCore"),
                                          FakeSensorHub.descriptor("network.quality"),
                                          FakeSensorHub.descriptor("system.serial", isIdentifying: true)])
        hub.publish("cpu.load.perCore", .vector([10, 20]))
        hub.publish("cpu.load.perCore", .vector([11, 21]))
        #expect(hub.history("cpu.load.perCore", element: 1).map(\.value) == [20, 21])
        #expect(hub.historyCapacity("cpu.load.perCore") == 2_400)

        hub.onDemand = ["network.quality": .recorded, "system.serial": .reveal]
        hub.record([MetricReading(id: "network.quality", value: .vector([1, 2])),
                    MetricReading(id: "cpu.load.perCore", value: .vector([0]))])
        #expect(hub.recorded.map(\.id) == ["network.quality"])
        hub.revealValues["system.serial"] = MetricReading(id: "system.serial", value: .text("X"))
        #expect(await hub.reveal("system.serial")?.value.text == "X")
        #expect(hub.latest("system.serial") == nil)
        let refreshed = await hub.refresh(["cpu.load.perCore"])
        #expect(refreshed.map(\.id) == ["cpu.load.perCore"])
        #expect(hub.refreshRequests == [["cpu.load.perCore"]])
    }
}

@MainActor private final class DisplayBox {
    var set: Set<DisplaySignature> = [DisplaySignature(id: 1, width: 100, height: 100)]
}

@MainActor @Suite struct HardwareChangeMonitorTests {
    /// A wake or lid event posts screen parameters with the same displays: nothing to rediscover.
    @Test func anIdenticalDisplaySetDoesNotFireButAddOrRemoveDoes() {
        let displays = DisplayBox()
        let monitor = HardwareChangeMonitor(notificationCenter: NotificationCenter(), watchCameras: false,
                                            displaySnapshot: { displays.set })
        var calls: [Set<HardwareChange>] = []
        let token = monitor.observe { calls.append($0) }
        monitor.note(.displays)
        monitor.flush()
        #expect(calls.isEmpty)
        displays.set.insert(DisplaySignature(id: 2, width: 200, height: 100))
        monitor.note(.displays)
        monitor.flush()
        #expect(calls == [[.displays]])
        monitor.note(.displays)                       // same set again
        monitor.flush()
        #expect(calls.count == 1)
        displays.set.removeFirst()
        monitor.note(.displays)
        monitor.flush()
        #expect(calls.count == 2)
        token.cancel()
    }

    /// External displays drop offline during sleep: nothing is reported until the wake, then once.
    @Test func noRediscoveryWhileAsleepThenOneOnWake() {
        let displays = DisplayBox()
        let workspace = NotificationCenter()
        var asleep = false
        let monitor = HardwareChangeMonitor(notificationCenter: NotificationCenter(), watchCameras: false,
                                            displaySnapshot: { displays.set }, isAsleep: { asleep },
                                            workspaceCenter: workspace)
        var calls: [Set<HardwareChange>] = []
        let token = monitor.observe { calls.append($0) }
        asleep = true
        displays.set = []                                 // the external display went offline
        monitor.note(.displays)
        monitor.flush()
        #expect(calls.isEmpty)
        displays.set = [DisplaySignature(id: 1, width: 100, height: 100)]   // and came back
        asleep = false
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        monitor.flush()
        #expect(calls.isEmpty)                            // same displays as before sleep: nothing changed
        displays.set.insert(DisplaySignature(id: 2, width: 100, height: 100))
        asleep = true
        monitor.note(.displays)
        monitor.flush()
        #expect(calls.isEmpty)
        asleep = false
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        monitor.flush()
        #expect(calls == [[.displays]])
        token.cancel()
    }

    @Test func listensOnlyWhileObservedAndCoalescesBursts() async {
        let center = NotificationCenter()
        let displays = DisplayBox()
        let monitor = HardwareChangeMonitor(notificationCenter: center, coalesce: .milliseconds(30), watchCameras: false,
                                            displaySnapshot: { displays.set })
        #expect(!monitor.isListening)
        var calls: [Set<HardwareChange>] = []
        let token = monitor.observe { calls.append($0) }
        #expect(monitor.isListening)
        displays.set.insert(DisplaySignature(id: 2, width: 100, height: 100))
        for _ in 0..<5 { center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil) }
        for _ in 0..<100 where calls.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(calls == [[.displays]])
        token.cancel()
        #expect(!monitor.isListening)
        center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(calls.count == 1)
    }
}
