import CoreGraphics
import Foundation
import Observation
import QalmCore

// The snap picker (design spec 4.3): a small panel showing the real screen that places the target
// window as keys are pressed. A mode: every key moves the window at once, Return keeps it, Esc
// puts it back. Keys reach it only through its own panel's `sendEvent`.

/// A key pressed in the picker panel, already decoded from the `NSEvent`.
enum PickerKey: Equatable, Sendable {
    case left, right, up, down
    case returnKey, escape, space, backspace
    case tab(backward: Bool)
    case commandK
    /// A printable character without ⌘ or ⌃, lowercased.
    case character(String)
}

/// What a key asks for.
enum PickerAction: Equatable, Sendable {
    case command(WindowCommand)
    /// Saved layout n (0-based) of the first nine.
    case applyLayout(Int)
    case beginSave
    case cycleTarget(backward: Bool)
    case keep
    case revert
    case openActions
    case ignored
}

enum SnapPickerModel {
    /// The key map (spec 4.3 table). ← → cycle ½ → ⅔ → ⅓ through the snapper's own cycle.
    static func action(for key: PickerKey) -> PickerAction {
        switch key {
        case .left: return .command(.snap(.leftHalf))
        case .right: return .command(.snap(.rightHalf))
        case .up: return .command(.snap(.topHalf))
        case .down: return .command(.snap(.bottomHalf))
        case .space: return .command(.snap(.maximize))
        case .returnKey: return .keep
        case .escape: return .revert
        case .tab(let backward): return .cycleTarget(backward: backward)
        case .commandK: return .openActions
        case .backspace: return .ignored
        case .character(let text):
            switch text.lowercased() {
            case "u": return .command(.snap(.topLeft))
            case "i": return .command(.snap(.topRight))
            case "j": return .command(.snap(.bottomLeft))
            case "k": return .command(.snap(.bottomRight))
            case "d": return .command(.snap(.firstThird))
            case "f": return .command(.snap(.centerThird))
            case "g": return .command(.snap(.lastThird))
            case "m": return .command(.snap(.maximize))
            case "c": return .command(.snap(.center))
            case "r": return .command(.restore)
            case "n": return .command(.snap(.nextDisplay))
            case "p": return .command(.snap(.previousDisplay))
            case "s": return .beginSave
            case "1", "2", "3", "4", "5", "6", "7", "8", "9":
                return .applyLayout(Int(text)! - 1)
            default: return .ignored
            }
        }
    }

    /// How many `nextDisplay` presses take a window from display `current` to `destination`
    /// (indices into `screens`), following the snapper's display order. 0 when already there.
    static func nextDisplaySteps(from current: Int, to destination: Int, screens: [ScreenInfo]) -> Int {
        let order = ScreenGeometry.displayOrder(ScreenGeometry.axScreens(screens))
        guard let a = order.firstIndex(of: current), let b = order.firstIndex(of: destination) else { return 0 }
        return ((b - a) % order.count + order.count) % order.count
    }

    /// "960 × 1080 at 0, 25": size and the origin relative to the display's top-left corner.
    static func statusText(frame: CGRect, display: CGRect?) -> String {
        let origin = display.map { CGPoint(x: frame.minX - $0.minX, y: frame.minY - $0.minY) } ?? frame.origin
        return "\(GhostGeometry.sizeText(frame)) at \(Int(origin.x.rounded())), \(Int(origin.y.rounded()))"
    }

    /// The target window's next index when Tab cycles among `count` windows.
    static func cycledIndex(_ index: Int, count: Int, backward: Bool) -> Int {
        guard count > 0 else { return 0 }
        return ((index + (backward ? -1 : 1)) % count + count) % count
    }

    static let fullScreenTitle = "Full-screen windows can't be arranged"
}

/// A window of the target app the picker can act on.
@MainActor struct PickerWindow {
    var window: any SnappableWindow
    var title: String
}

/// The target app's windows, and making one of them the app's focused window without activating
/// qalm (`AXMain` + `AXRaise` on the user's Tab press).
@MainActor protocol PickerWindowSourcing: AnyObject {
    /// The app's standard windows in its own order; the focused one is marked by `focusedIndex`.
    func windows(of pid: pid_t?) -> (windows: [PickerWindow], focusedIndex: Int?)
    func focus(_ window: any SnappableWindow, pid: pid_t?)
    /// The app's name and bundle path (for the title row).
    func appInfo(pid: pid_t?) -> (name: String, bundlePath: String?)
}

/// What the picker needs from the feature. Every key goes through `perform`, the path the command
/// bar uses for a non-frontmost qalm (`WindowsFeature.run(_:pid:)`).
@MainActor struct SnapPickerActions {
    var perform: @MainActor (WindowCommand, pid_t?) -> SnapOutcome?
    /// Puts a window back to a frame (Esc).
    var revert: @MainActor (any SnappableWindow, CGRect) -> Void
    var layoutNames: @MainActor () -> [String]
    /// Applies a saved layout; returns every window it moved with the frame it had before.
    var applyLayout: @MainActor (String) -> [(window: any SnappableWindow, from: CGRect)]
    /// Records the arrangement now; saving happens later with the typed name.
    var captureLayout: @MainActor () -> WindowLayout?
    var saveLayout: @MainActor (WindowLayout) -> Bool
    var suggestedLayoutName: @MainActor () -> String
    var layoutPreview: @MainActor (String) -> MiniScreenSpec?
    var beep: @MainActor () -> Void
}

/// What the panel draws. Owned by the visible panel; dropped on close.
@MainActor @Observable final class SnapPickerState {
    var title = ""
    var appName = ""
    var bundlePath: String?
    var displayNames: [String] = []
    var displayIndex = 0
    var spec: MiniScreenSpec = .placeholder
    /// The ghost under the hovered tile (unit rect), drawn over `spec`.
    var hoverGhost: CGRect?
    /// A hovered layout chip swaps the mini screen for that layout's preview.
    var layoutPreview: MiniScreenSpec?
    var hoveredTile: PlacementTileKind?
    var isFullScreen = false
    var layouts: [String] = []
    var isSaving = false
    var saveName = ""
    var status = ""
    var lastFrame: CGRect?
    let actions = ActionPanelModel()

    init() {}

    /// The spec on screen: a layout preview, or the live screen with the hover ghost.
    var shownSpec: MiniScreenSpec {
        if let layoutPreview { return layoutPreview }
        var spec = self.spec
        if let hoverGhost { spec.ghost = hoverGhost }
        return spec
    }
}

/// Drives one open picker. Pure decisions in `SnapPickerModel`; this holds the session.
@MainActor final class SnapPickerController {
    let state = SnapPickerState()
    let pid: pid_t?
    private let source: any PickerWindowSourcing
    private let actions: SnapPickerActions
    private let screens: @MainActor () -> [ScreenInfo]
    private let specBuilder: @MainActor (_ target: CGRect?, _ ghost: CGRect?) -> MiniScreenSpec?
    private let close: @MainActor () -> Void

    private var windows: [PickerWindow] = []
    private var targetIndex = 0
    /// Every window this session moved, with the frame it had when the picker first saw it.
    private var originals: [(window: any SnappableWindow, frame: CGRect)] = []
    private var pendingLayout: WindowLayout?
    private(set) var isClosed = false

    init(pid: pid_t?, source: any PickerWindowSourcing, actions: SnapPickerActions,
         screens: @escaping @MainActor () -> [ScreenInfo],
         specBuilder: @escaping @MainActor (_ target: CGRect?, _ ghost: CGRect?) -> MiniScreenSpec?,
         displayNames: [String] = [], close: @escaping @MainActor () -> Void) {
        self.pid = pid
        self.source = source
        self.actions = actions
        self.screens = screens
        self.specBuilder = specBuilder
        self.close = close
        state.displayNames = displayNames
        let listed = source.windows(of: pid)
        windows = listed.windows
        targetIndex = listed.focusedIndex ?? 0
        let info = source.appInfo(pid: pid)
        state.appName = info.name
        state.bundlePath = info.bundlePath
        state.layouts = Array(actions.layoutNames().prefix(9))
        rememberOriginal()
        refresh(frame: target?.frame())
    }

    var target: (any SnappableWindow)? { windows.indices.contains(targetIndex) ? windows[targetIndex].window : nil }
    var targetCount: Int { windows.count }

    /// The frame the current target had when the picker first saw it.
    var frameAtOpen: CGRect? {
        guard let target else { return nil }
        return originals.first { $0.window.isSameWindow(as: target) }?.frame
    }

    // MARK: - Keys

    /// Returns true when the key was used (the panel then swallows it).
    @discardableResult
    func handle(_ key: PickerKey) -> Bool {
        guard !isClosed else { return false }
        if state.actions.isOpen { return handleActionPanel(key) }
        if state.isSaving { return handleSaving(key) }
        let action = SnapPickerModel.action(for: key)
        if state.isFullScreen {
            switch action {
            case .keep, .revert: break
            case .ignored: return false
            default:
                actions.beep()
                return true
            }
        }
        switch action {
        case .command(let command): apply(command)
        case .applyLayout(let index):
            guard state.layouts.indices.contains(index) else {
                actions.beep()
                return true
            }
            applyLayout(state.layouts[index])
        case .beginSave: beginSave()
        case .cycleTarget(let backward): cycleTarget(backward: backward)
        case .keep: keep()
        case .revert: revert()
        case .openActions: openActions()
        case .ignored: return false
        }
        return true
    }

    /// Applies a placement to the target (keys and tile clicks).
    func apply(_ command: WindowCommand) {
        guard !state.isFullScreen else { return }
        rememberOriginal()
        guard let outcome = actions.perform(command, pid) else { return }
        if case .placed(let frame, _) = outcome { refresh(frame: frame) }
    }

    func applyLayout(_ name: String) {
        // Every window the layout moves is recorded, so Esc puts all of them back, not only the target.
        for moved in actions.applyLayout(name) { remember(moved.window, moved.from) }
        refresh(frame: target?.frame())
    }

    /// Return: keep where the window is and close.
    func keep() { finish() }

    /// Esc: every moved window back to its frame at open (within the snapper's 1 pt), then close.
    func revert() {
        for original in originals.reversed() {
            if let now = original.window.frame(), SnapGeometry.matches(now, original.frame) { continue }
            actions.revert(original.window, original.frame)
        }
        finish()
    }

    /// The panel closed on its own (lost key status): keep.
    func panelClosed() {
        isClosed = true
    }

    // MARK: - Hover

    func hover(tile: PlacementTileKind?) {
        state.hoveredTile = tile
        guard let tile, let ghost = ghostUnit(for: tile) else {
            state.hoverGhost = nil
            return
        }
        state.hoverGhost = ghost
    }

    func hover(layout name: String?) {
        state.layoutPreview = name.flatMap { actions.layoutPreview($0) }
    }

    /// Display menu: move the window to display `index` by repeating next-display.
    func moveToDisplay(_ index: Int) {
        guard let frame = target?.frame() else { return }
        let screens = screens()
        guard let current = MiniScreenBuilder.screenIndex(for: frame, screens: screens) else { return }
        let steps = SnapPickerModel.nextDisplaySteps(from: current, to: index, screens: screens)
        for _ in 0..<steps { apply(.snap(.nextDisplay)) }
    }

    // MARK: - Target cycling

    func cycleTarget(backward: Bool) {
        guard windows.count > 1 else {
            actions.beep()
            return
        }
        targetIndex = SnapPickerModel.cycledIndex(targetIndex, count: windows.count, backward: backward)
        if let target { source.focus(target, pid: pid) }
        rememberOriginal()
        refresh(frame: target?.frame())
    }

    // MARK: - Saving a layout inline

    func beginSave() {
        guard let captured = actions.captureLayout(), !captured.windows.isEmpty else {
            actions.beep()
            return
        }
        pendingLayout = captured
        state.saveName = actions.suggestedLayoutName()
        state.isSaving = true
    }

    private func handleSaving(_ key: PickerKey) -> Bool {
        switch key {
        case .escape:
            endSave()
        case .returnKey:
            let name = state.saveName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, var layout = pendingLayout else {
                actions.beep()
                return true
            }
            layout.name = name
            if actions.saveLayout(layout) {
                state.layouts = Array(actions.layoutNames().prefix(9))
                state.status = "Saved layout \(name)"
            } else {
                actions.beep()
            }
            endSave()
        case .backspace:
            if !state.saveName.isEmpty { state.saveName.removeLast() }
        case .space:
            state.saveName += " "
        case .character(let text):
            state.saveName += text
        default:
            break
        }
        return true
    }

    private func endSave() {
        state.isSaving = false
        state.saveName = ""
        pendingLayout = nil
    }

    // MARK: - ⌘K

    func openActions() {
        state.actions.open([
            ActionPanelEntry(id: "keep", title: "Keep", symbol: "checkmark", shortcut: ["↩"]) { [weak self] in self?.keep() },
            ActionPanelEntry(id: "revert", title: "Revert", symbol: "arrow.uturn.backward", shortcut: ["esc"]) { [weak self] in
                self?.revert()
            },
            ActionPanelEntry(id: "restore", title: "Restore the frame from before qalm", symbol: "clock.arrow.circlepath",
                             shortcut: ["R"]) { [weak self] in self?.apply(.restore) },
            ActionPanelEntry(id: "next", title: "Move to next display", symbol: "display.2", shortcut: ["N"]) { [weak self] in
                self?.apply(.snap(.nextDisplay))
            },
            ActionPanelEntry(id: "save", title: "Save layout…", symbol: "square.and.arrow.down", shortcut: ["S"]) { [weak self] in
                self?.beginSave()
            },
        ])
    }

    private func handleActionPanel(_ key: PickerKey) -> Bool {
        let panel = state.actions
        switch key {
        case .escape, .commandK: panel.close()
        case .up: panel.move(-1)
        case .down: panel.move(1)
        case .backspace: panel.backspace()
        case .character(let text): panel.type(text)
        case .space: panel.type(" ")
        case .returnKey:
            let chosen = panel.chosen
            panel.close()
            chosen?.run()
        default: break
        }
        return true
    }

    // MARK: - State

    private func rememberOriginal() {
        guard let target, let frame = target.frame() else { return }
        remember(target, frame)
    }

    private func remember(_ window: any SnappableWindow, _ frame: CGRect) {
        guard !originals.contains(where: { $0.window.isSameWindow(as: window) }) else { return }
        originals.append((window, frame))
    }

    private func refresh(frame: CGRect?) {
        let current = windows.indices.contains(targetIndex) ? windows[targetIndex] : nil
        state.isFullScreen = current?.window.isFullScreen ?? false
        state.title = state.isFullScreen ? SnapPickerModel.fullScreenTitle
            : (current?.title.isEmpty == false ? current!.title : state.appName)
        state.lastFrame = frame
        state.spec = specBuilder(frame, nil) ?? .placeholder
        state.hoverGhost = state.hoveredTile.flatMap { ghostUnit(for: $0) }
        let screens = screens()
        if let frame, let index = MiniScreenBuilder.screenIndex(for: frame, screens: screens) {
            state.displayIndex = index
            let display = ScreenGeometry.axScreens(screens)[index].frame
            state.status = SnapPickerModel.statusText(frame: frame, display: display)
        } else {
            state.status = frame.map { SnapPickerModel.statusText(frame: $0, display: nil) } ?? ""
        }
    }

    /// The hovered tile's placement as a unit rect of the target's display.
    private func ghostUnit(for tile: PlacementTileKind) -> CGRect? {
        guard case .snap(let action) = tile, action.displayOffset == nil else { return nil }
        let screens = screens()
        let axScreens = ScreenGeometry.axScreens(screens)
        let frame = state.lastFrame
        let index = frame.flatMap { MiniScreenBuilder.screenIndex(for: $0, screens: screens) } ?? 0
        guard axScreens.indices.contains(index) else { return nil }
        let display = axScreens[index]
        let window = frame ?? SnapGeometry.centered(PlacementTiles.defaultWindow.size, in: display.visibleFrame)
        let placed = SnapGeometry.frame(for: action, step: 0, window: window, visible: display.visibleFrame)
        return MiniScreenSpec.unitRect(placed, in: display.frame)
    }

    private func finish() {
        guard !isClosed else { return }
        isClosed = true
        close()
    }
}
