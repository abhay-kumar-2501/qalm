import AppKit
import QalmCore
import SwiftUI

/// The panel window. Keys that need modifiers are handled here, before the search field sees them.
/// This sees only keys sent to this panel while it is key; it is not a global monitor. ⌘ held
/// (for the ⌘1…⌘9 badges) is read from this panel's own `flagsChanged` events.
@MainActor final class ClipboardPanel: FloatingPanel {
    var onKey: ((PanelKey) -> Void)?
    var onFlags: ((NSEvent.ModifierFlags) -> Void)?
    var keyContext: () -> ClipboardKeyContext = { ClipboardKeyContext() }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .flagsChanged { onFlags?(event.modifierFlags) }
        if handlePanelKey(event) { return }
        // Undo and redo of typing in the field when no Edit menu took them.
        if event.type == .keyDown, let field = firstResponder as? NSTextView, !field.hasMarkedText(),
           let action = ClipboardKeyMap.fieldEditAction(keyCode: event.keyCode, flags: event.modifierFlags),
           field.tryToPerform(action, with: self) {
            return
        }
        super.sendEvent(event)
    }

    /// ⌘-keys reach the window's key-equivalent pass before the app's main menu (its Edit menu
    /// owns ⌘Z), so the panel's own shortcuts are taken here first. Keys the map leaves to the
    /// field (⌘⌫ and ⌘Z while the query has text) go on to the menu and the field.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isKeyWindow || !shortcutsNeedKeyWindow else { return super.performKeyEquivalent(with: event) }
        return handlePanelKey(event) || super.performKeyEquivalent(with: event)
    }

    /// Shortcuts only while this panel is key; tests turn it off to drive a panel never shown.
    var shortcutsNeedKeyWindow = true

    /// Maps and handles a key down for the panel; false when the field should have it.
    private func handlePanelKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, !((firstResponder as? NSTextView)?.hasMarkedText() ?? false),
              let key = ClipboardKeyMap.key(keyCode: event.keyCode, flags: event.modifierFlags,
                                            characters: event.characters, context: keyContext()) else { return false }
        onKey?(key)
        return true
    }
}

/// What the panel's header and footer say, kept out of the view so tests can read it.
enum ClipboardPanelText {
    static let keyHints: [KeyHint] = [
        KeyHint(keys: ["↩"], action: "Paste"),
        KeyHint(keys: ["⇧", "↩"], action: "Plain"),
        KeyHint(keys: ["⌘", "↩"], action: "Copy"),
        KeyHint(keys: ["⌘", "P"], action: "Pin"),
        KeyHint(keys: ["⌘", "⌫"], action: "Delete"),
    ]

    /// Hints between `Paste ↩` and `Actions ⌘K` in the action bar.
    static let actionBarHints: [KeyHint] = [
        KeyHint(keys: ["⇧", "↩"], action: "Plain"),
        KeyHint(keys: ["⌘", "↩"], action: "Copy"),
    ]

    static let editingHints: [KeyHint] = [
        KeyHint(keys: ["⌘", "↩"], action: "Paste edited"),
        KeyHint(keys: ["esc"], action: "Done"),
    ]

    /// The footer while recording is paused.
    static let pausedText = "History paused. New copies are not saved."

    static func pauseHelp(paused: Bool) -> String {
        paused ? "Resume clipboard history" : "Pause clipboard history"
    }

    static func caption(items: Int) -> String { items == 1 ? "1 item" : "\(items) items" }

    /// The footer's left side: a status message wins over the counts.
    static func context(status: String?, items: Int, pinned: Int) -> String {
        if let status { return status }
        return "\(items) kept · \(pinned) pinned"
    }

    static let appNames: [String: String] = [
        "com.apple.Passwords": "Passwords",
        "com.apple.keychainaccess": "Keychain Access",
        "com.1password.1password": "1Password",
        "com.bitwarden.desktop": "Bitwarden",
        "org.keepassxc.keepassxc": "KeePassXC",
        "com.dashlane.Dashlane": "Dashlane",
        "in.sinew.Enpass-Desktop": "Enpass",
    ]

    /// "Never recorded from Passwords, 1Password… Edit" (design spec 6.3).
    static func privacyFootnote(excluded: [String]) -> String {
        let priority = ["Passwords", "1Password", "Bitwarden", "Keychain Access"]
        let names = excluded.map { appNames[$0] ?? $0.split(separator: ".").last.map(String.init) ?? $0 }
            .enumerated()
            .sorted { a, b in
                let pa = priority.firstIndex(of: a.element) ?? priority.count
                let pb = priority.firstIndex(of: b.element) ?? priority.count
                return pa != pb ? pa < pb : a.offset < b.offset
            }
            .map(\.element)
        guard !names.isEmpty else { return "Concealed items are never recorded. Edit" }
        let shown = Array(names.prefix(2))
        return "Never recorded from \(shown.joined(separator: ", "))\(names.count > 2 ? "…" : "") Edit"
    }

    /// Characters, words, lines of a text preview.
    static func stats(_ text: String) -> (characters: Int, words: Int, lines: Int) {
        var words = 0, lines = text.isEmpty ? 0 : 1, inWord = false
        for ch in text {
            if ch.isNewline { lines += 1 }
            if ch.isWhitespace || ch.isNewline { inWord = false } else if !inWord { inWord = true; words += 1 }
        }
        return (text.count, words, lines)
    }

    /// "Safari · 1.2 KB": the row's meta line.
    static func meta(for item: ClipboardItem) -> String {
        var parts: [String] = []
        if let name = item.sourceName { parts.append(name) }
        switch item.kind {
        case .files: if let detail = item.detail { parts.append(detail) }
        default: parts.append(ByteCountFormatter.string(fromByteCount: Int64(item.byteSize), countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    /// The row's title line.
    static func title(for item: ClipboardItem) -> String {
        switch item.kind {
        case .image:
            if let w = item.pixelWidth, let h = item.pixelHeight { return "Image \(w) × \(h)" }
            return "Image \(item.detail?.replacingOccurrences(of: "×", with: " × ") ?? "")".trimmingCharacters(in: .whitespaces)
        default:
            return item.preview.isEmpty ? "(empty)" : item.preview
        }
    }

    static func usedText(_ count: Int?) -> String {
        switch count ?? 0 {
        case 0: "Not yet"
        case 1: "Once"
        case let n: "\(n) times"
        }
    }

    /// The metadata grid under the preview (design spec 6.1), as label–value pairs.
    static func metadata(for item: ClipboardItem, detail: ClipboardDetail?, now: Date,
                         calendar: Calendar, locale: Locale = .current) -> [(String, String)] {
        var rows: [(String, String)] = []
        rows.append(("Source", item.sourceName ?? "Unknown"))
        rows.append(("Copied", ClipboardSections.timeLabel(for: item.date, now: now, calendar: calendar, locale: locale)))
        var type = item.resolvedFlavor.title
        if item.resolvedFlavor == .code, let language = item.language, language != "code" {
            type = "Code · \(languageName(language))"
        }
        if item.kind == .image { type = "PNG image" }
        rows.append(("Type", type))
        rows.append(("Size", ByteCountFormatter.string(fromByteCount: Int64(item.byteSize), countStyle: .file)))
        rows.append(("Used", usedText(item.useCount)))
        if let w = item.pixelWidth, let h = item.pixelHeight { rows.append(("Pixels", "\(w) × \(h)")) }
        if item.kind == .files { rows.append(("Files", item.detail ?? "")) }
        if let detail, let text = detail.text, [.text, .richText, .code].contains(item.resolvedFlavor) {
            // Counted once by the detail loader, off the main actor; counted here only for a
            // detail built some other way (tests).
            let s = detail.stats.map { ($0.characters, $0.words, $0.lines) } ?? stats(text)
            rows.append(("Characters", s.0.formatted()))
            rows.append(("Words", s.1.formatted()))
            rows.append(("Lines", s.2.formatted()))
        }
        return rows
    }

    static func languageName(_ language: String) -> String {
        switch language {
        case "json": "JSON"
        case "html": "HTML"
        case "sql": "SQL"
        case "javascript": "JavaScript"
        case "c": "C"
        default: language.prefix(1).uppercased() + language.dropFirst()
        }
    }
}

/// Offscreen renders swap AppKit-backed controls (field, segmented picker, text editor) for
/// drawn look-alikes, since `ImageRenderer` cannot draw AppKit views.
struct ClipboardOffscreenKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var clipboardOffscreen: Bool {
        get { self[ClipboardOffscreenKey.self] }
        set { self[ClipboardOffscreenKey.self] = newValue }
    }
}

/// The history panel (design spec 6.1): search zone, list beside a type-aware detail pane,
/// action bar; ⌘K actions overlay bottom-trailing; ⌘Y image zoom over everything.
struct ClipboardPanelView: View {
    @Bindable var model: ClipboardPanelModel
    @FocusState private var searchFocused: Bool
    @Environment(\.clipboardOffscreen) private var offscreen

    static let defaultSize = CGSize(width: 860, height: 540)
    static let minimumSize = CGSize(width: 640, height: 400)
    /// Below this width the detail pane hides.
    static let detailThreshold: CGFloat = 720
    static let listWidth: CGFloat = 340
    static let searchHeight: CGFloat = 52

    static func showsDetail(width: CGFloat) -> Bool { width >= detailThreshold }

    var body: some View {
        GeometryReader { geometry in
            let showsDetail = Self.showsDetail(width: geometry.size.width)
            VStack(spacing: 0) {
                searchZone
                Divider()
                HStack(spacing: 0) {
                    ClipboardListView(model: model)
                        .frame(width: showsDetail ? Self.listWidth : nil)
                        .frame(maxWidth: showsDetail ? nil : .infinity)
                    if showsDetail {
                        Divider()
                        ClipboardDetailView(model: model)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(minHeight: 0, maxHeight: .infinity)
                .clipped()
                actionBar
            }
            .overlay(alignment: .bottomTrailing) {
                if model.actions.isOpen {
                    ActionPanelView(model: model.actions)
                        .padding(.trailing, 10)
                        .padding(.bottom, NativeKitMetrics.actionBarHeight + 6)
                        .transition(.opacity)
                }
            }
            .overlay {
                if model.isZoomed, let image = model.detail?.image {
                    ImageZoomView(image: image, title: model.selectedItem.map(ClipboardPanelText.title(for:)) ?? "")
                        .transition(.opacity)
                }
            }
        }
        .frame(minWidth: Self.minimumSize.width, minHeight: Self.minimumSize.height)
        .nativeAnimation(NativeMotion.fade, value: model.actions.isOpen)
        .nativeAnimation(NativeMotion.fade, value: model.isZoomed)
        .onAppear { searchFocused = true }
    }

    private var searchZone: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.title3)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            if offscreen {
                Text(model.query.isEmpty ? "Search clipboard history" : model.query)
                    .font(NativeType.panelField)
                    .foregroundStyle(model.query.isEmpty ? .tertiary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField("Search clipboard history", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(NativeType.panelField)
                    .focused($searchFocused)
                    .frame(maxWidth: .infinity)
            }
            chips
            pauseButton
            PanelCloseButton()   // like Esc: fade out, focus back to the user's app
        }
        .padding(.horizontal, 16)
        .frame(height: Self.searchHeight)
    }

    /// Pause or resume recording. Shown filled while paused so the state is visible at a glance.
    private var pauseButton: some View {
        Button {
            model.togglePause()
        } label: {
            Image(systemName: model.isPaused ? "pause.circle.fill" : "pause.circle")
                .font(.title3)
                .foregroundStyle(model.isPaused ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
        }
        .buttonStyle(.borderless)
        .focusable(false)
        .help(ClipboardPanelText.pauseHelp(paused: model.isPaused))
        .accessibilityLabel(ClipboardPanelText.pauseHelp(paused: model.isPaused))
    }

    @ViewBuilder private var chips: some View {
        if offscreen {
            HStack(spacing: 0) {
                ForEach(ClipboardChip.allCases) { chip in
                    Text(chip.title)
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background {
                            if chip == model.chip {
                                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color(nsColor: .controlColor))
                                    .shadow(color: .black.opacity(0.15), radius: 0.5, y: 0.5)
                            }
                        }
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.quaternary.opacity(0.7)))
        } else {
            Picker("Type", selection: $model.chip) {
                ForEach(ClipboardChip.allCases) { chip in
                    Text(chip.title).tag(chip)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel("Type")
        }
    }

    private var actionBar: some View {
        let editing = model.isEditing
        return ActionBar(status: ActionBarStatus(model.footerText),
                         primary: editing ? nil : "Paste",
                         hints: editing ? ClipboardPanelText.editingHints : ClipboardPanelText.actionBarHints,
                         showsActions: !editing)
    }
}

/// ⌘Y: the image fills the whole panel; Esc or ⌘Y again leaves.
struct ImageZoomView: View {
    let image: CGImage
    let title: String

    var body: some View {
        ZStack {
            Rectangle().fill(.regularMaterial)
            Checkerboard().opacity(0.5)
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .padding(16)
        }
        .overlay(alignment: .topLeading) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(10)
        }
        .accessibilityElement()
        .accessibilityLabel("Zoomed image, \(title)")
        .accessibilityHint("Press Escape to close")
    }
}

/// The transparency checkerboard behind images and translucent colours.
struct Checkerboard: View {
    var cell: CGFloat = 8

    var body: some View {
        Canvas { context, size in
            let light = Color(white: 0.92), dark = Color(white: 0.78)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(light))
            var path = Path()
            let cols = Int(ceil(size.width / cell)), rows = Int(ceil(size.height / cell))
            for row in 0..<rows {
                for col in 0..<cols where (row + col) % 2 == 1 {
                    path.addRect(CGRect(x: CGFloat(col) * cell, y: CGFloat(row) * cell, width: cell, height: cell))
                }
            }
            context.fill(path, with: .color(dark))
        }
        .accessibilityHidden(true)
    }
}
