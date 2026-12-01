import Foundation
@testable import AvionicsCore

func makeTempDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("AvionicsCoreTests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

struct FakeSystemShortcuts: SystemShortcutProviding {
    var entries: [SystemShortcut] = []
    func symbolicHotKeys() -> [SystemShortcut] { entries }
}

@MainActor final class FakeRegistrar: HotkeyRegistrar {
    var onPressed: (@MainActor (UInt32) -> Void)?
    private(set) var registered: [UInt32: KeyCombo] = [:]
    /// Combos the "system" refuses, with the status to return.
    var refused: [KeyCombo: Int32] = [:]
    private(set) var registerCalls = 0

    func register(_ combo: KeyCombo, id: UInt32) -> Int32 {
        registerCalls += 1
        if let status = refused[combo] { return status }
        if registered.values.contains(combo) { return -9878 }   // eventHotKeyExistsErr
        registered[id] = combo
        return 0
    }

    func unregister(id: UInt32) { registered.removeValue(forKey: id) }

    func press(_ combo: KeyCombo) {
        guard let id = registered.first(where: { $0.value == combo })?.key else { return }
        onPressed?(id)
    }
}

extension KeyCombo {
    static func k(_ code: UInt32, _ mods: ModifierSet) -> KeyCombo { KeyCombo(keyCode: code, modifiers: mods) }
}
