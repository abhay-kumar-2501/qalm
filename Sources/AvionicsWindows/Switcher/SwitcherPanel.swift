import AppKit
import AvionicsCore
import SwiftUI

/// Shows the switcher in a centred, non-activating `FloatingPanel`. While the panel is visible
/// it installs a *local* event monitor (events for Avionics' own windows only) for `keyDown` and
/// `flagsChanged`; the monitor is removed when the panel hides.
@MainActor final class SwitcherPanelPresenter: SwitcherPresenting {
    static let width: CGFloat = 560
    static let rowHeight: CGFloat = 38
    static let headerHeight: CGFloat = 40
    static let maxVisibleRows = 10

    private var panel: FloatingPanel?
    private var monitor: Any?
    private var callbacks: SwitcherCallbacks?
    private var icons: [pid_t: NSImage] = [:]

    func show(_ model: SwitcherViewModel, callbacks: SwitcherCallbacks) {
        self.callbacks = callbacks
        let rowCount = min(model.session?.rows.count ?? 1, Self.maxVisibleRows)
        let size = NSSize(width: Self.width, height: Self.headerHeight + CGFloat(rowCount) * Self.rowHeight + 12)
        let panel = self.panel ?? FloatingPanel(size: size)
        self.panel = panel
        panel.closesOnEscape = false        // Esc goes through `callbacks.key(.cancel)`
        panel.closesOnResignKey = true
        panel.isMovableByWindowBackground = false
        panel.onClose = { [weak self] in self?.panelDidClose() }
        panel.setContent(SwitcherView(model: model, icon: { [weak self] pid in self?.icon(for: pid) },
                                      onClick: { id in callbacks.clicked(id) }))
        panel.setContentSize(size)
        installMonitor()
        panel.show(.centeredOnMouseScreen)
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
        panel?.setContent(nil as EmptyView?)
    }

    private func icon(for pid: pid_t) -> NSImage? {
        if let icon = icons[pid] { return icon }
        let icon = NSRunningApplication(processIdentifier: pid)?.icon
        icons[pid] = icon
        return icon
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
                return callbacks.key(key)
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
        switch Int(event.keyCode) {
        case 126: return .up
        case 125: return .down
        case 48: return .tab(backward: flags.contains(.shift))
        case 36, 76: return .commit
        case 53: return .cancel
        case 51: return .deleteBackward
        default: break
        }
        guard flags.isDisjoint(with: [.command, .control]),
              let chars = event.characters, !chars.isEmpty,
              chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 })
        else { return nil }
        return .text(chars)
    }
}

/// Rows: app icon, window title, app name. No thumbnails in the MVP.
struct SwitcherView: View {
    let model: SwitcherViewModel
    let icon: @MainActor (pid_t) -> NSImage?
    let onClick: @MainActor (SwitcherRow.ID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if let session = model.session {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(session.visible.enumerated()), id: \.element.id) { index, row in
                                rowView(row, selected: index == session.selectedIndex)
                                    .id(row.id)
                                    .onTapGesture { onClick(row.id) }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .onChange(of: session.selected?.id) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
                if session.visible.isEmpty {
                    Text("No matching windows").foregroundStyle(.secondary).padding()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "macwindow.on.rectangle").foregroundStyle(.secondary)
            let filter = model.session?.filter ?? ""
            Text(filter.isEmpty ? "Type to filter windows" : filter)
                .foregroundStyle(filter.isEmpty ? .secondary : .primary)
                .lineLimit(1)
            Spacer()
        }
        .font(.system(size: 15))
        .padding(.horizontal, 14)
        .frame(height: SwitcherPanelPresenter.headerHeight)
    }

    private func rowView(_ row: SwitcherRow, selected: Bool) -> some View {
        HStack(spacing: 10) {
            if let image = icon(row.pid) {
                Image(nsImage: image).resizable().frame(width: 24, height: 24)
            } else {
                Image(systemName: "macwindow").frame(width: 24, height: 24)
            }
            Text(row.title).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            if row.isMinimized {
                Image(systemName: "arrow.down.right.and.arrow.up.left").foregroundStyle(.secondary)
            }
            Text(row.appName).foregroundStyle(.secondary).lineLimit(1)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 12)
        .frame(height: SwitcherPanelPresenter.rowHeight)
        .background(selected ? Color.accentColor.opacity(0.25) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
    }
}
