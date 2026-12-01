import AppKit
import Foundation
import Observation
import QalmCore

/// Saved window layouts, in `window-layouts.json` in the qalm data folder. Loaded on first use,
/// written atomically after every change. Decoding is tolerant: a layout that does not decode is
/// dropped, and an unreadable file is set aside as `window-layouts.json.corrupt` and treated as
/// empty rather than blocking the feature.
@MainActor @Observable final class WindowLayoutStore {
    static let fileName = "window-layouts.json"

    private struct File: Codable {
        var version = 1
        var layouts: [WindowLayout]

        init(layouts: [WindowLayout]) { self.layouts = layouts }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = (try? container.decode(Int.self, forKey: .version)) ?? 1
            var items = try container.nestedUnkeyedContainer(forKey: .layouts)
            var layouts: [WindowLayout] = []
            while !items.isAtEnd {
                if let layout = try? items.decode(WindowLayout.self) {
                    layouts.append(layout)
                } else {
                    _ = try? items.decode(Discard.self)      // skip the bad element and carry on
                }
            }
            self.layouts = layouts
        }

        private struct Discard: Decodable {}
        private enum CodingKeys: String, CodingKey { case version, layouts }
    }

    let fileURL: URL
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var items: [WindowLayout] = []
    /// Bumped on every change so SwiftUI views reading `layouts` refresh.
    private var revision = 0

    init(directory: URL = SettingsStore.defaultDirectory) {
        fileURL = directory.appendingPathComponent(Self.fileName)
    }

    /// Layouts in the order saved (a re-saved name keeps its place).
    var layouts: [WindowLayout] {
        _ = revision
        loadIfNeeded()
        return items
    }

    func layout(named name: String) -> WindowLayout? {
        layouts.first { Self.same($0.name, name) }
    }

    /// Re-reads the file (after an outside edit).
    func reload() {
        loaded = false
        loadIfNeeded()
        revision += 1
    }

    /// Adds the layout, replacing one with the same name (case-insensitive).
    @discardableResult
    func save(_ layout: WindowLayout) -> Bool {
        loadIfNeeded()
        var layout = layout
        layout.name = layout.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !layout.name.isEmpty else { return false }
        if let i = items.firstIndex(where: { Self.same($0.name, layout.name) }) {
            items[i] = layout
        } else {
            items.append(layout)
        }
        return persist()
    }

    /// Renames a layout. False when `newName` is empty, the layout is missing, or another layout
    /// already has that name.
    @discardableResult
    func rename(_ name: String, to newName: String) -> Bool {
        loadIfNeeded()
        let newName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, let i = items.firstIndex(where: { Self.same($0.name, name) }) else { return false }
        if items.indices.contains(where: { $0 != i && Self.same(items[$0].name, newName) }) { return false }
        items[i].name = newName
        return persist()
    }

    @discardableResult
    func delete(_ name: String) -> Bool {
        loadIfNeeded()
        guard let i = items.firstIndex(where: { Self.same($0.name, name) }) else { return false }
        items.remove(at: i)
        return persist()
    }

    /// "Layout 1", "Layout 2", ...: the first name not taken.
    func suggestedName() -> String {
        var n = 1
        while layout(named: "Layout \(n)") != nil { n += 1 }
        return "Layout \(n)"
    }

    // MARK: - Persistence

    private static func same(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        items = []
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let file = try? decoder.decode(File.self, from: data) {
            items = file.layouts
        } else {
            let aside = fileURL.appendingPathExtension("corrupt")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: fileURL, to: aside)
        }
    }

    private func persist() -> Bool {
        revision += 1
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try encoder.encode(File(layouts: items)).write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

/// Asks for a layout name.
@MainActor protocol LayoutNamePrompting: AnyObject {
    /// nil when cancelled or empty.
    func askName(suggestion: String) async -> String?
}

@MainActor final class AlertLayoutNamePrompter: LayoutNamePrompting {
    init() {}

    func askName(suggestion: String) async -> String? {
        let previous = NSWorkspace.shared.frontmostApplication
        let alert = NSAlert()
        alert.messageText = "Save Window Layout"
        alert.informativeText = "Name this layout. It will appear in the command bar as “Layout: name”."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = suggestion
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate()
        let response = alert.runModal()
        if let previous, previous != NSRunningApplication.current { previous.activate() }
        guard response == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}
