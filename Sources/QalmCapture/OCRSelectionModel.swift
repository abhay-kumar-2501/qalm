import CoreGraphics
import Foundation

/// The selection state machine of the text-from-screen overlay (design spec 7.1). Pure: the
/// overlay feeds it mouse and key events in view points (origin top-left) and acts on the
/// returned `Update` (show the card and read the region, cancel, tick the trackpad).
///
/// Phases: `idle` (nothing selected), `dragging` (a rectangle, a handle or a move in progress),
/// `card` (a selection with the result card under it) and `selected` (the card was dismissed with
/// Esc; the selection stays). Any change to a settled selection shows the card again.
public struct OCRSelectionModel: Equatable {
    public enum Phase: Sendable, Equatable { case idle, dragging, selected, card }

    /// Corners and edge midpoints of the selection.
    public enum Handle: Sendable, Equatable, CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    /// What the overlay must do after an event.
    public struct Update: Sendable, Equatable {
        /// The selection settled: show (or refresh) the card and read the region.
        public var commit = false
        /// Leave the overlay without touching the pasteboard.
        public var cancel = false
        /// The rectangle just snapped to the selected lines: `Haptics.tick(.alignment)`.
        public var snapped = false
        /// Hide the card (a drag started or Esc went back to the selection).
        public var hideCard = false
        public init(commit: Bool = false, cancel: Bool = false, snapped: Bool = false, hideCard: Bool = false) {
            self.commit = commit
            self.cancel = cancel
            self.snapped = snapped
            self.hideCard = hideCard
        }
        public static let none = Update()
    }

    enum Drag: Equatable {
        case create(anchor: CGPoint)
        case move(start: CGPoint, original: CGRect)
        case resize(Handle, original: CGRect)
    }

    public static let handleSize: CGFloat = 6
    /// Handles are easier to hit than to see.
    public static let handleHitRadius: CGFloat = 8
    /// A press that moves less than this is a click.
    public static let clickSlop: CGFloat = 3
    /// Arrow nudge: 1 pt, 10 with ⇧.
    public static let nudge: CGFloat = 1
    public static let bigNudge: CGFloat = 10

    public private(set) var phase: Phase = .idle
    public private(set) var lines: [OCRLine] = []
    public private(set) var paragraphs: [[Int]] = []
    public private(set) var rect: CGRect?
    public private(set) var selected: Set<Int> = []
    /// The view bounds the selection is kept inside.
    public var bounds: CGRect

    private(set) var drag: Drag?
    private var pressPoint: CGPoint?
    private var pressLine: Int?
    private var moved = false
    private var wasSnapped = false

    public init(bounds: CGRect, lines: [OCRLine] = []) {
        self.bounds = bounds
        setLines(lines)
    }

    /// True while a handle is being dragged (the loupe shows).
    public var isDraggingHandle: Bool {
        if case .resize = drag { return moved }
        return false
    }

    /// The selected lines in reading order.
    public var selectedLines: [OCRLine] { lines.filter { selected.contains($0.id) } }

    // MARK: Analysis

    /// Pass 1 arrived (or refined): keep the rectangle, recompute what it covers.
    public mutating func setLines(_ newLines: [OCRLine]) {
        lines = newLines
        paragraphs = OCRBlocks.paragraphs(from: newLines)
        if let rect { selected = OCRBlocks.covered(lines, by: rect) } else { selected = [] }
    }

    // MARK: Mouse

    public mutating func mouseDown(at point: CGPoint, shift: Bool = false, clickCount: Int = 1) -> Update {
        pressPoint = point
        pressLine = OCRBlocks.hit(point, in: lines)
        moved = false
        wasSnapped = false
        drag = nil
        if clickCount >= 2, let line = pressLine, let paragraph = OCRBlocks.paragraph(containing: line, in: paragraphs) {
            pressPoint = nil
            return select(Set(paragraph))
        }
        if let rect, let handle = Self.handle(at: point, of: rect) {
            drag = .resize(handle, original: rect)
            return .none
        }
        if shift, let line = pressLine {
            pressPoint = nil
            var ids = selected
            if ids.contains(line) { ids.remove(line) } else { ids.insert(line) }
            return select(ids)
        }
        if let rect, rect.contains(point) {
            drag = .move(start: point, original: rect)
        } else {
            drag = .create(anchor: point)
        }
        return .none
    }

    /// `option` held disables snapping.
    public mutating func mouseDragged(to point: CGPoint, option: Bool = false) -> Update {
        guard let drag, let pressPoint else { return .none }
        if !moved {
            guard hypot(point.x - pressPoint.x, point.y - pressPoint.y) >= Self.clickSlop else { return .none }
            moved = true
        }
        let wasCard = phase == .card
        phase = .dragging
        var candidate: CGRect
        var snapping = !option
        switch drag {
        case .create(let anchor):
            candidate = OCRGeometry.rect(from: anchor, to: point).intersection(bounds)
            if candidate.isNull { candidate = CGRect(origin: anchor, size: .zero) }
        case .move(let start, let original):
            candidate = Self.moved(original, by: CGSize(width: point.x - start.x, height: point.y - start.y), in: bounds)
            snapping = false
        case .resize(let handle, let original):
            candidate = Self.resized(original, handle: handle, to: point).intersection(bounds)
            if candidate.isNull { candidate = original }
        }
        var update = Update(hideCard: wasCard)
        selected = OCRBlocks.covered(lines, by: candidate)
        if snapping {
            let result = OCRBlocks.snap(candidate, to: OCRBlocks.union(of: selected, in: lines))
            candidate = result.rect
            update.snapped = result.snapped && !wasSnapped
            wasSnapped = result.snapped
        } else {
            wasSnapped = false
        }
        rect = candidate
        return update
    }

    public mutating func mouseUp(at point: CGPoint) -> Update {
        defer {
            drag = nil
            pressPoint = nil
            pressLine = nil
            moved = false
            wasSnapped = false
        }
        guard let drag, pressPoint != nil else { return .none }
        if !moved {
            switch drag {
            case .resize:
                return .none
            case .create, .move:
                if let line = pressLine { return select([line]) }
                if case .create = drag, rect != nil { return clear() }
                return .none
            }
        }
        guard let rect, rect.width >= OCRGeometry.minimumSide, rect.height >= OCRGeometry.minimumSide else {
            return clear()
        }
        phase = .card
        return Update(commit: true)
    }

    // MARK: Keys

    public enum Key: Sendable, Equatable {
        case escape
        case selectAll
        case tab(backward: Bool)
        /// Arrow keys: `dx`, `dy` in −1, 0, 1. `big` is ⇧, `resize` is ⌥.
        case arrow(dx: Int, dy: Int, big: Bool, resize: Bool)
        /// Return with the card hidden: show it again.
        case confirm
    }

    public mutating func key(_ key: Key) -> Update {
        switch key {
        case .escape:
            if phase == .card {
                phase = .selected
                return Update(hideCard: true)
            }
            return Update(cancel: true)
        case .selectAll:
            guard !lines.isEmpty else { return .none }
            return select(Set(lines.map(\.id)))
        case .tab(let backward):
            guard let index = OCRBlocks.paragraphIndex(after: selected, in: paragraphs, backward: backward) else { return .none }
            return select(Set(paragraphs[index]))
        case .arrow(let dx, let dy, let big, let resize):
            guard let current = rect, drag == nil else { return .none }
            let step = big ? Self.bigNudge : Self.nudge
            let delta = CGSize(width: CGFloat(dx) * step, height: CGFloat(dy) * step)
            let next = resize ? Self.grown(current, by: delta, in: bounds) : Self.moved(current, by: delta, in: bounds)
            guard next != current else { return .none }
            rect = next
            selected = OCRBlocks.covered(lines, by: next)
            phase = .card
            return Update(commit: true)
        case .confirm:
            guard rect != nil, phase == .selected else { return .none }
            phase = .card
            return Update(commit: true)
        }
    }

    // MARK: Helpers

    private mutating func select(_ ids: Set<Int>) -> Update {
        guard let union = OCRBlocks.union(of: ids, in: lines) else { return clear() }
        selected = ids
        rect = union.intersection(bounds)
        phase = .card
        return Update(commit: true)
    }

    private mutating func clear() -> Update {
        let hadCard = phase == .card
        rect = nil
        selected = []
        phase = .idle
        return Update(hideCard: hadCard)
    }

    /// The handle under `point`, if any.
    public static func handle(at point: CGPoint, of rect: CGRect) -> Handle? {
        Handle.allCases.first { hypot(point.x - center(of: $0, in: rect).x, point.y - center(of: $0, in: rect).y) <= handleHitRadius }
    }

    /// Where a handle is drawn.
    public static func center(of handle: Handle, in r: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: CGPoint(x: r.minX, y: r.minY)
        case .top: CGPoint(x: r.midX, y: r.minY)
        case .topRight: CGPoint(x: r.maxX, y: r.minY)
        case .right: CGPoint(x: r.maxX, y: r.midY)
        case .bottomRight: CGPoint(x: r.maxX, y: r.maxY)
        case .bottom: CGPoint(x: r.midX, y: r.maxY)
        case .bottomLeft: CGPoint(x: r.minX, y: r.maxY)
        case .left: CGPoint(x: r.minX, y: r.midY)
        }
    }

    /// `rect` with the dragged handle at `point`; dragging past the opposite edge flips.
    public static func resized(_ r: CGRect, handle: Handle, to p: CGPoint) -> CGRect {
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        switch handle {
        case .topLeft: minX = p.x; minY = p.y
        case .top: minY = p.y
        case .topRight: maxX = p.x; minY = p.y
        case .right: maxX = p.x
        case .bottomRight: maxX = p.x; maxY = p.y
        case .bottom: maxY = p.y
        case .bottomLeft: minX = p.x; maxY = p.y
        case .left: minX = p.x
        }
        return CGRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
    }

    /// `rect` offset by `delta`, kept wholly inside `bounds`.
    public static func moved(_ r: CGRect, by delta: CGSize, in bounds: CGRect) -> CGRect {
        var out = r.offsetBy(dx: delta.width, dy: delta.height)
        out.origin.x = min(max(out.minX, bounds.minX), max(bounds.minX, bounds.maxX - out.width))
        out.origin.y = min(max(out.minY, bounds.minY), max(bounds.minY, bounds.maxY - out.height))
        return out
    }

    /// ⌥ + arrows: the right and bottom edges move by `delta`; never smaller than the minimum
    /// selection side, never outside `bounds`.
    public static func grown(_ r: CGRect, by delta: CGSize, in bounds: CGRect) -> CGRect {
        let width = min(max(OCRGeometry.minimumSide, r.width + delta.width), bounds.maxX - r.minX)
        let height = min(max(OCRGeometry.minimumSide, r.height + delta.height), bounds.maxY - r.minY)
        return CGRect(x: r.minX, y: r.minY, width: max(0, width), height: max(0, height))
    }

    /// The size capsule text: `412 × 96`.
    public static func sizeLabel(_ r: CGRect) -> String {
        "\(Int(r.width.rounded())) × \(Int(r.height.rounded()))"
    }
}

// MARK: Key map

/// Modifier keys, without AppKit so the map is testable.
public struct OCRModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let shift = OCRModifiers(rawValue: 1)
    public static let option = OCRModifiers(rawValue: 2)
    public static let command = OCRModifiers(rawValue: 4)
    public static let control = OCRModifiers(rawValue: 8)
}

/// Everything a key can do in the overlay.
public enum OCRCommand: Sendable, Equatable {
    case selection(OCRSelectionModel.Key)
    // Card (spec 7.1 result card).
    case copy, copyOneLine, append, copyImage, toggleLineBreaks, open, actions
    // ⌘K panel.
    case panelUp, panelDown, panelRun, panelClose, panelBackspace, panelType(String)
}

public enum OCRKeyMap {
    static let escape: UInt16 = 53, returnKey: UInt16 = 36, enter: UInt16 = 76, tab: UInt16 = 48, delete: UInt16 = 51
    static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126

    /// The command for a key press. `cardVisible` enables the card keys; `panelOpen` routes typing
    /// to the ⌘K panel first.
    public static func command(keyCode: UInt16, characters: String, modifiers: OCRModifiers,
                               cardVisible: Bool, panelOpen: Bool) -> OCRCommand? {
        let mods = modifiers.subtracting(.control)
        let char = characters.lowercased()
        if panelOpen {
            switch keyCode {
            case escape: return .panelClose
            case up: return .panelUp
            case down: return .panelDown
            case returnKey, enter: return .panelRun
            case delete: return .panelBackspace
            default:
                if mods == [.command], char == "k" { return .panelClose }
                guard mods.isDisjoint(with: [.command]), let scalar = characters.unicodeScalars.first,
                      !CharacterSet.controlCharacters.contains(scalar) else { return nil }
                return .panelType(characters)
            }
        }
        switch keyCode {
        case escape: return .selection(.escape)
        case tab: return .selection(.tab(backward: mods.contains(.shift)))
        case left, right, up, down:
            let dx = keyCode == left ? -1 : keyCode == right ? 1 : 0
            let dy = keyCode == up ? -1 : keyCode == down ? 1 : 0
            return .selection(.arrow(dx: dx, dy: dy, big: mods.contains(.shift), resize: mods.contains(.option)))
        case returnKey, enter:
            guard cardVisible else { return mods.isEmpty ? .selection(.confirm) : nil }
            if mods == [.option] { return .copyOneLine }
            if mods == [.command] { return .append }
            return mods.isEmpty ? .copy : nil
        default: break
        }
        if mods.isEmpty, char == "a" { return .selection(.selectAll) }
        guard cardVisible else { return nil }
        if mods == [.command, .shift], char == "c" { return .copyImage }
        if mods == [.command], char == "o" { return .open }
        if mods == [.command], char == "k" { return .actions }
        if mods.isEmpty, char == "l" { return .toggleLineBreaks }
        return nil
    }
}
