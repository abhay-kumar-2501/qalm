import AppKit
import Observation
import QalmCore
import SwiftUI

// The colour card (design spec 7.3): after a pick, a 300 × 196 glass card near the pointer shows
// the colour, its five formats (⌘1…⌘5 copy), contrast against white and black and the recent
// colours (← → retarget). It is shown with `orderFrontRegardless`, not made key, so the user's
// app keeps typing focus; it becomes key only when clicked or when opened from the command bar.
// While it is visible and not key, one cancellable `Task.sleep` closes it after 6 s.

/// What the card shows.
@MainActor @Observable final class ColorCardModel {
    private(set) var recent: [String]
    private(set) var index: Int
    /// The format last copied for the colour shown; nil after retargeting.
    var copied: ColorFormat?

    init(recent: [String], hex: String, copied: ColorFormat?) {
        let normalized = hex.uppercased()
        var list = recent.map { $0.uppercased() }
        if !list.contains(normalized) { list.insert(normalized, at: 0) }
        let kept = Array(list.prefix(RecentColors.limit))
        self.recent = kept
        self.index = kept.firstIndex(of: normalized) ?? 0
        self.copied = copied
    }

    var hex: String { recent.indices.contains(index) ? recent[index] : "#000000" }
    var color: RGBColor { RGBColor(hex: hex) ?? .black }

    /// ← (−1) is newer, → (+1) older; stops at the ends.
    func retarget(by delta: Int) {
        let next = ColorCardLogic.retargeted(index, by: delta, count: recent.count)
        guard next != index else { return }
        index = next
        copied = nil
    }

    func select(_ newIndex: Int) {
        guard recent.indices.contains(newIndex), newIndex != index else { return }
        index = newIndex
        copied = nil
    }
}

enum ColorCardLogic {
    static let size = CGSize(width: 300, height: 196)
    static let autoClose: Duration = .seconds(6)

    static func retargeted(_ index: Int, by delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(index + delta, 0), count - 1)
    }

    enum Command: Equatable {
        case copy(ColorFormat)
        case retarget(Int)
        case close
    }

    /// ⌘1…⌘5 copy a format, ← → retarget, Esc closes.
    static func command(keyCode: UInt16, characters: String, modifiers: OCRModifiers) -> Command? {
        switch keyCode {
        case 53: return .close
        case 123: return modifiers.isEmpty ? .retarget(-1) : nil
        case 124: return modifiers.isEmpty ? .retarget(1) : nil
        default: break
        }
        guard modifiers == [.command], let digit = Int(characters), (1...ColorFormat.allCases.count).contains(digit) else { return nil }
        return .copy(ColorFormat.allCases[digit - 1])
    }
}

extension RGBColor {
    var swiftUIColor: Color { Color(.sRGB, red: red, green: green, blue: blue) }
}

/// The card's SwiftUI content.
struct ColorCardView: View {
    @Bindable var model: ColorCardModel
    var copy: @MainActor (ColorFormat) -> Void
    /// False draws a flat material stand-in (offscreen renders cannot draw glass).
    var usesGlass = false

    var body: some View {
        let color = model.color
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(color.swiftUIColor)
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
                        .frame(width: 96, height: 96)
                        .accessibilityLabel("Colour \(model.hex)")
                    Text(model.hex)
                        .font(.system(size: 22, weight: .medium).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .textSelection(.disabled)
                }
                .frame(width: 104)
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(ColorFormat.allCases.enumerated()), id: \.element) { index, format in
                        formatRow(format, index: index, color: color)
                    }
                    Spacer(minLength: 4)
                    contrastRow("White", ratio: ColorContrast.ratio(color, .white))
                    contrastRow("Black", ratio: ColorContrast.ratio(color, .black))
                }
            }
            .frame(height: 132)
            recentStrip
        }
        .padding(14)
        .frame(width: ColorCardLogic.size.width, height: ColorCardLogic.size.height, alignment: .topLeading)
        .background {
            if !usesGlass {
                let shape = RoundedRectangle(cornerRadius: NativeMetrics.panelCornerRadius, style: .continuous)
                shape.fill(.regularMaterial)
                    .overlay(shape.fill(Color(nsColor: .windowBackgroundColor).opacity(0.78)))
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.08)))
            }
        }
        .nativeAnimation(NativeMotion.settle, value: model.hex)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Colour \(model.hex)")
    }

    private func formatRow(_ format: ColorFormat, index: Int, color: RGBColor) -> some View {
        Button {
            copy(format)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .opacity(model.copied == format ? 1 : 0)
                    .frame(width: 12)
                    .accessibilityHidden(true)
                Text(format.shortTitle)
                    .lineLimit(1)
                Spacer(minLength: 4)
                ShortcutText(["⌘", "\(index + 1)"])
                    .font(NativeType.keyHint)
            }
            .frame(height: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(format.string(for: color))
        .accessibilityLabel("Copy as \(format.shortTitle), \(format.string(for: color))")
        .accessibilityValue(model.copied == format ? "Copied" : "")
    }

    private func contrastRow(_ against: String, ratio: Double) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(against == "White" ? Color.white : Color.black)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.25)))
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)
            Text(ColorContrast.label(ratio))
                .font(NativeType.meta)
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Contrast against \(against.lowercased()): \(ColorContrast.label(ratio))")
    }

    private var recentStrip: some View {
        HStack(spacing: 5) {
            ForEach(Array(model.recent.enumerated()), id: \.offset) { index, hex in
                let selected = index == model.index
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill((RGBColor(hex: hex) ?? .black).swiftUIColor)
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: selected ? 2 : 0.5))
                    .frame(width: 18, height: 18)
                    .onTapGesture { model.select(index) }
                    .accessibilityLabel("Recent colour \(hex)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .frame(height: 18)
    }
}

/// The card's window: a non-activating `FloatingPanel`; keys are read only while it is key.
@MainActor final class ColorCardPanel: FloatingPanel {
    var onKey: ((ColorCardLogic.Command) -> Bool)?
    var onBecameKey: (() -> Void)?

    init() {
        super.init(size: ColorCardLogic.size)
        // Esc and the arrows are routed through `onKey`.
        closesOnEscape = true
    }

    override func becomeKey() {
        super.becomeKey()
        onBecameKey?()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            var mods: OCRModifiers = []
            let flags = event.modifierFlags
            if flags.contains(.shift) { mods.insert(.shift) }
            if flags.contains(.option) { mods.insert(.option) }
            if flags.contains(.command) { mods.insert(.command) }
            if flags.contains(.control) { mods.insert(.control) }
            if let command = ColorCardLogic.command(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers ?? "",
                                                    modifiers: mods), onKey?(command) == true {
                return
            }
        }
        super.sendEvent(event)
    }
}

/// Shows and hides the card. The panel is built once; its content and model are dropped on close.
@MainActor final class ColorCardPresenter {
    private let copy: @MainActor (String, ColorFormat) -> Void
    private var panel: ColorCardPanel?
    private var model: ColorCardModel?
    private var autoClose: Task<Void, Never>?

    init(copy: @escaping @MainActor (String, ColorFormat) -> Void) {
        self.copy = copy
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    /// `makeKey` is true only when the user opened it on purpose (the command bar).
    func show(recent: [String], hex: String, copied: ColorFormat?, makeKey: Bool) {
        let model = ColorCardModel(recent: recent, hex: hex, copied: copied)
        self.model = model
        let panel = self.panel ?? ColorCardPanel()
        self.panel = panel
        let copyAction: @MainActor (ColorFormat) -> Void = { [weak self, weak model] format in
            guard let self, let model else { return }
            self.copy(model.hex, format)
            model.copied = format
        }
        panel.setContent(ColorCardView(model: model, copy: copyAction, usesGlass: true))
        panel.onKey = { [weak self, weak model] command in
            guard let self, let model else { return false }
            switch command {
            case .copy(let format): copyAction(format)
            case .retarget(let delta): model.retarget(by: delta)
            case .close: self.close()
            }
            return true
        }
        panel.onBecameKey = { [weak self] in
            // The user is working with it: no auto-close.
            self?.autoClose?.cancel()
            self?.autoClose = nil
        }
        panel.onClose = { [weak self] in self?.tearDown() }
        panel.position(.nearMouse)
        autoClose?.cancel()
        if makeKey {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
            autoClose = Task { [weak self] in
                try? await Task.sleep(for: ColorCardLogic.autoClose)
                guard !Task.isCancelled else { return }
                self?.close()
            }
        }
    }

    func close() {
        if let panel, panel.isVisible { panel.close() } else { tearDown() }
    }

    private func tearDown() {
        autoClose?.cancel()
        autoClose = nil
        panel?.onKey = nil
        panel?.onBecameKey = nil
        panel?.setContent(Optional<EmptyView>.none)
        model = nil
    }
}
