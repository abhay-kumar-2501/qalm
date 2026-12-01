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
                          fileSearch: FileSearch(), power: PowerState(), log: Log())
    }

    @Test func settingsDirectoryDefaultsToApplicationSupport() {
        #expect(makeContext().settingsDirectory == SettingsStore.defaultDirectory)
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
