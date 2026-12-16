import AppKit
import QalmCore
import SwiftUI

/// Shows the switcher in a centred, non-activating `FloatingPanel`. While the panel is visible
/// it installs a *local* event monitor (events for qalm's own windows only, filtered to this
/// panel's window number) for `keyDown` and `flagsChanged`; the monitor is removed when the panel
/// hides. Thumbnails (grid, opt-in) are owned by the visible panel and dropped on close.
@MainActor final class SwitcherPanelPresenter: SwitcherPresenting {
    static var width: CGFloat { 720 }
    static var rowHeight: CGFloat { 48 }
    /// The panel field with the live filter text.
    static var filterHeight: CGFloat { 44 }
    static let maxVisibleRows = 9

    /// Panel height for `rows` rows in `sections` sections (list mode).
    static func listHeight(rows: Int, sections: Int) -> CGFloat {
        let shown = CGFloat(min(max(rows, 1), maxVisibleRows))
        let headers = CGFloat(min(sections, 2)) * NativeKitMetrics.sectionHeaderHeight
        return filterHeight + headers + shown * rowHeight + 12 + NativeKitMetrics.actionBarHeight
    }

    private var panel: FloatingPanel?
    private var monitor: Any?
    private var callbacks: SwitcherCallbacks?
    private weak var model: SwitcherViewModel?
    private var icons: [pid_t: NSImage] = [:]
    private var thumbnails: WindowThumbnails?
    private let thumbnailsAllowed: @MainActor () -> Bool

    /// `thumbnailsAllowed` is checked on show; the environment parameter is kept for the call site.
    init(hud: HUDEnvironment? = nil, thumbnailsAllowed: @escaping @MainActor () -> Bool = { false }) {
        self.thumbnailsAllowed = thumbnailsAllowed
    }

    func show(_ model: SwitcherViewModel, callbacks: SwitcherCallbacks) {
        self.callbacks = callbacks
        self.model = model
        let panel = self.panel ?? FloatingPanel(size: size(for: model))
        self.panel = panel
        panel.closesOnEscape = false        // Esc goes through `callbacks.key(.cancel)`
        panel.closesOnResignKey = true
        panel.isMovableByWindowBackground = false
        panel.onClose = { [weak self] in self?.panelDidClose() }
        let screens = LiveScreenProvider().screens
        let names = NSScreen.screens.map(\.localizedName)
        if model.gridAvailable, thumbnailsAllowed() { thumbnails = WindowThumbnails() }
        let view = SwitcherView(model: model, screens: screens, displayNames: names.count > 1 ? names : [],
                                thumbnails: thumbnails?.store,
                                icon: { [weak self] row in self?.icon(for: row) },
                                onClick: { id in callbacks.clicked(id) })
        panel.setContent(view)
        panel.setContentSize(size(for: model))
        installMonitor()
        panel.show(.centeredOnMouseScreen)
        loadThumbnailsIfNeeded()
    }

    func hide() {
        removeMonitor()
        panel?.close()
        releaseContent()
    }

    private func panelDidClose() {
        removeMonitor()
        let callbacks = self.callbacks
        releaseContent()
        callbacks?.closed()
    }

    private func releaseContent() {
        callbacks = nil
        icons = [:]
        thumbnails?.cancel()
        thumbnails = nil
        panel?.setContent(nil as EmptyView?)
    }

    private func icon(for row: SwitcherRow) -> NSImage? {
        if let icon = icons[row.pid] { return icon }
        let icon = row.bundlePath.map { IconCache.shared.icon(forFile: URL(fileURLWithPath: $0)) }
            ?? NSRunningApplication(processIdentifier: row.pid)?.icon
        icons[row.pid] = icon
        return icon
    }

    private func size(for model: SwitcherViewModel) -> NSSize {
        let rows = model.session?.visible ?? []
        if model.style == .grid {
            return NSSize(width: max(SwitcherGridView.width(count: rows.count), 480),
                          height: Self.filterHeight + SwitcherGridView.height(count: rows.count)
                              + NativeKitMetrics.actionBarHeight)
        }
        return NSSize(width: Self.width,
                      height: Self.listHeight(rows: rows.count, sections: SwitcherSections.sections(rows).count))
    }

    /// After a key: the row count or the style may have changed.
    private func refreshLayout() {
        guard let panel, panel.isVisible, let model else { return }
        let size = size(for: model)
        if panel.frame.size != size {
            var frame = panel.frame
            frame.origin.x += (frame.width - size.width) / 2
            frame.origin.y += frame.height - size.height        // keep the top edge
            frame.size = size
            panel.setFrame(frame, display: true)
        }
        loadThumbnailsIfNeeded()
    }

    private func loadThumbnailsIfNeeded() {
        guard let thumbnails, let model, model.style == .grid, let session = model.session else { return }
        // Visible tiles first: from the selected tile's page onwards, then the rest.
        let rows = session.visible
        let page = SwitcherGrid.columns * SwitcherGrid.visibleRows
        let start = (session.selectedIndex / page) * page
        let ordered = Array(rows[min(start, rows.count)...]) + Array(rows[..<min(start, rows.count)])
        thumbnails.load(ordered.compactMap(\.windowNumber))
    }

    // MARK: - Local monitor

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            // Local monitors run on the main thread. Only plain values cross the isolation hop.
            let isFlagsChanged = event.type == .flagsChanged
            let held = !event.modifierFlags.intersection([.control, .option]).isEmpty
            let key = isFlagsChanged ? nil : Self.key(for: event)
            let windowNumber = event.windowNumber
            let swallow = MainActor.assumeIsolated { () -> Bool in
                guard let self, let panel = self.panel, panel.windowNumber == windowNumber,
                      let callbacks = self.callbacks else { return false }
                if isFlagsChanged {
                    callbacks.modifiersChanged(held)
                    return false
                }
                guard let key else { return false }
                let handled = callbacks.key(key)
                self.refreshLayout()
                return handled
            }
            return swallow ? nil : event
        }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    static func key(for event: NSEvent) -> SwitcherKey? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) {
            // ⌘W is matched by the letter, not the key position (like `FloatingPanel`'s close shortcut).
            if event.charactersIgnoringModifiers?.lowercased() == "w" { return .cancel }   // closes the switcher
            switch Int(event.keyCode) {
            case 51: return .closeWindow            // ⌫: clears the filter, else closes the selected window
            case 46: return .minimize               // M
            case 4: return .hideApp                 // H
            case 5: return .toggleStyle             // G
            case 36, 76: return .commitMaximize
            default: return nil
            }
        }
        switch Int(event.keyCode) {
        case 126: return .up
        case 125: return .down
        case 123: return .left
        case 124: return .right
        case 48: return .tab(backward: flags.contains(.shift))
        case 36, 76: return .commit
        case 53: return .cancel
        case 51: return .deleteBackward
        default: break
        }
        // The switcher opens with ⌃⌥ held: typing must work with them still down, so ⌃ and ⌥ do
        // not block text (only ⌘ does). ⌃ turns a key into a control character, so then the key's
        // own letter is read; otherwise `characters` is used, so what ⌥ really types on a
        // non-US layout (⌥7 is | on a German keyboard) arrives as typed.
        guard !flags.contains(.command),
              let chars = flags.contains(.control) ? event.charactersIgnoringModifiers : event.characters,
              !chars.isEmpty,
              chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 })
        else { return nil }
        return .text(chars)
    }
}

/// The switcher (design spec 4.4): the live filter field, then "This Space" and "Other windows"
/// (or the grid), and the footer. Rows are 48 high: app icon, window title with the app name
/// inline, badges, and a position glyph showing where the window is.
struct SwitcherView: View {
    let model: SwitcherViewModel
    let screens: [ScreenInfo]
    /// Display names when more than one display is attached (for the display tag), else empty.
    let displayNames: [String]
    var thumbnails: WindowThumbnailStore?
    let icon: @MainActor (SwitcherRow) -> NSImage?
    let onClick: @MainActor (SwitcherRow.ID) -> Void

    /// Plain stacks instead of scroll views (offscreen renders, where scroll views draw empty).
    var staticLayout = false

    static let positionGlyphSize = CGSize(width: 40, height: 26)

    var body: some View {
        VStack(spacing: 0) {
            filterField
            if let session = model.session {
                if session.visible.isEmpty {
                    Text("No matching windows")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.style == .grid {
                    SwitcherGridView(session: session, screens: screens, thumbnails: thumbnails, icon: icon,
                                     onClick: onClick, staticLayout: staticLayout)
                } else {
                    list(session)
                }
            }
            Spacer(minLength: 0)
            ActionBar(status: ActionBarStatus(SwitcherSections.countText(model.session?.rows.count ?? 0)),
                      primary: nil, hints: hints, showsActions: false)
        }
    }

    private var hints: [KeyHint] {
        var hints = [KeyHint(keys: ["⇥"], action: "Next"), KeyHint(keys: ["↩"], action: "Switch"),
                     KeyHint(keys: ["⌘", "⌫"], action: "Close window"), KeyHint(keys: ["esc"], action: "Cancel")]
        if model.gridAvailable {
            hints.insert(KeyHint(keys: ["⌘", "G"], action: model.style == .grid ? "List" : "Grid"), at: 3)
        }
        return hints
    }

    private var filterField: some View {
        let filter = model.session?.filter ?? ""
        return HStack(spacing: 8) {
            Image(systemName: "macwindow.on.rectangle").foregroundStyle(.secondary)
            Text(filter.isEmpty ? "Type to filter windows" : filter)
                .font(NativeType.panelField)
                .foregroundStyle(filter.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                .lineLimit(1)
            Spacer()
            PanelCloseButton()
                .padding(.trailing, -8)
        }
        .padding(.horizontal, 16)
        .frame(height: SwitcherPanelPresenter.filterHeight)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Filter")
        .accessibilityValue(filter)
    }

    @ViewBuilder
    private func list(_ session: SwitcherSession) -> some View {
        let selectedID = session.selected?.id
        if staticLayout {
            VStack(spacing: 0) { listRows(session, selectedID: selectedID) }
                .padding(.vertical, 6)
                .padding(.horizontal, NativeKitMetrics.listInset)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) { listRows(session, selectedID: selectedID) }
                        .padding(.vertical, 6)
                        .padding(.horizontal, NativeKitMetrics.listInset)
                        .nativeAnimation(NativeMotion.fade, value: session.visible.map(\.id))
                }
                .onChange(of: selectedID) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
    }

    @ViewBuilder
    private func listRows(_ session: SwitcherSession, selectedID: SwitcherRow.ID?) -> some View {
        ForEach(SwitcherSections.sections(session.visible), id: \.title) { section in
            NativeSectionHeader(section.title)
            ForEach(section.rows) { row in
                rowView(row, selected: row.id == selectedID)
                    .id(row.id)
                    .onTapGesture { onClick(row.id) }
                    .transition(.opacity)
            }
        }
    }

    private func displayName(_ row: SwitcherRow) -> String? {
        guard let index = row.screenIndex, displayNames.indices.contains(index) else { return nil }
        return displayNames[index]
    }

    private func rowView(_ row: SwitcherRow, selected: Bool) -> some View {
        let display = displayName(row)
        return HStack(spacing: 10) {
            Group {
                if let image = icon(row) {
                    Image(nsImage: image).resizable()
                } else {
                    Image(systemName: "macwindow").foregroundStyle(.secondary)
                }
            }
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
            HStack(spacing: 6) {
                Text(row.title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                if row.title != row.appName {
                    Text(row.appName)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .font(NativeType.rowTitle)
            badges(row, display: display)
            Spacer(minLength: 8)
            MiniScreenView(spec: MiniScreenBuilder.positionGlyph(frame: row.frame, screens: screens), showsWallpaper: false)
                .frame(width: Self.positionGlyphSize.width, height: Self.positionGlyphSize.height)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .frame(height: SwitcherPanelPresenter.rowHeight)
        .nativeSelection(selected)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.title == row.appName ? row.title : "\(row.title), \(row.appName)")
        .accessibilityValue(SwitcherSections.badgeLabels(row, displayName: display).joined(separator: ", "))
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    @ViewBuilder
    private func badges(_ row: SwitcherRow, display: String?) -> some View {
        HStack(spacing: 5) {
            if row.isMinimized {
                Image(systemName: "minus.circle")
                    .accessibilityLabel("Minimized")
            } else if !row.isOnScreen {
                Image(systemName: row.isAppHidden ? "eye.slash" : "rectangle.on.rectangle.slash")
                    .accessibilityLabel(row.isAppHidden ? "Hidden" : "On another Space")
            }
            if let display {
                Text(display)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                    .accessibilityLabel("On \(display)")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
