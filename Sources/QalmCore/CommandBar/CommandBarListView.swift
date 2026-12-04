import AppKit
import SwiftUI

/// Rows report their bounds so the list can draw one selection shape behind the selected one.
struct CommandRowFrameKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// True in offscreen renders (`ImageRenderer` draws no AppKit-backed views): the list is laid
/// out without its scroll view and the focused slider is drawn instead of hosted.
struct CommandBarOffscreenKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var commandBarOffscreen: Bool {
        get { self[CommandBarOffscreenKey.self] }
        set { self[CommandBarOffscreenKey.self] = newValue }
    }
}

/// The sectioned results (design spec 3.4–3.7): sticky headers, the hero card, 40 pt rows and
/// the emoji grid. The selection is a single shape in the list's background that slides to the
/// selected row's reported frame (`NativeMotion.select`); rows draw content only.
struct CommandBarListView: View {
    let model: CommandBarModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.commandBarOffscreen) private var offscreen

    var body: some View {
        let selectedID = model.selectedItem?.id
        if offscreen {
            content(selectedID: selectedID)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    content(selectedID: selectedID)
                }
                .scrollIndicators(.automatic)
                .onChange(of: selectedID) { _, new in
                    guard let new else { return }
                    proxy.scrollTo(new)
                    NSAccessibility.post(element: NSApp as Any, notification: .selectedRowsChanged)
                }
            }
        }
    }

    private func content(selectedID: String?) -> some View {
        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
            ForEach(model.sections) { section in
                Section {
                    if section.kind == .group(.emoji), model.emojiGridActive {
                        emojiGrid(section)
                    } else {
                        ForEach(section.items) { item in
                            rowView(item, selectedID: selectedID)
                        }
                    }
                } header: {
                    if let title = section.title {
                        // Leading 16 = list inset 6 + the header's own 10. The thin material
                        // keeps a pinned header legible over rows scrolling under it.
                        NativeSectionHeader(title)
                            .background(Rectangle().fill(.ultraThinMaterial).padding(.horizontal, -CommandBarLayout.listInset))
                    }
                }
            }
        }
        .padding(CommandBarLayout.listInset)
        .backgroundPreferenceValue(CommandRowFrameKey.self) { anchors in
            GeometryReader { geometry in
                if let selectedID, let anchor = anchors[selectedID] {
                    let rect = geometry[anchor]
                    RoundedRectangle(cornerRadius: NativeKitMetrics.listRowCornerRadius, style: .continuous)
                        .fill(NativeSelectionBackground.fill(dark: scheme == .dark,
                                                             increasedContrast: contrast == .increased))
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .animation(NativeMotion.resolved(NativeMotion.select, reduceMotion: reduceMotion), value: rect)
                }
            }
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func rowView(_ item: CommandItem, selectedID: String?) -> some View {
        let index = model.indexByID[item.id] ?? 0
        let selected = item.id == selectedID
        if item.id == model.heroID, let card = item.preview?.answer {
            // The card is its own selection: the sliding shape skips it (no frame reported).
            CommandBarHeroView(card: card)
                .padding(CommandBarLayout.listInset)
                .contentShape(Rectangle())
                .onTapGesture { CommandBarClick.handle(index, model: model) }
                .id(item.id)
                .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            CommandBarRowView(
                item: item, index: index, selected: selected, query: model.query,
                showsBadge: model.commandHeld && index < 9, detailOpen: model.detailOpen,
                running: isRunning(item),
                controlFocused: selected && model.controlFocused,
                controlValue: selected ? model.controlValue : nil,
                choiceIndex: selected ? model.choiceIndex : nil,
                onControlValue: model.onControlValue, onChoice: model.onChoice)
            .anchorPreference(key: CommandRowFrameKey.self, value: .bounds) { [item.id: $0] }
            .contentShape(Rectangle())
            .onTapGesture { CommandBarClick.handle(index, model: model) }
            .id(item.id)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private func isRunning(_ item: CommandItem) -> Bool {
        guard item.resolvedGroup == .apps, !model.runningAppPaths.isEmpty else { return false }
        switch item.preview {
        case .app(let url): return model.runningAppPaths.contains(url.standardizedFileURL.path)
        default: break
        }
        if case .fileIcon(let url) = item.icon { return model.runningAppPaths.contains(url.standardizedFileURL.path) }
        return false
    }

    private func emojiGrid(_ section: CommandSection) -> some View {
        let columns = Array(repeating: GridItem(.fixed(CommandBarLayout.emojiCell), spacing: 0),
                            count: CommandBarLayout.emojiColumns)
        let cap = CommandBarLayout.emojiColumns * CommandBarLayout.emojiRows
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
            ForEach(section.items.prefix(cap)) { item in
                let index = model.indexByID[item.id] ?? 0
                Text(CommandBarRules.emojiGlyph(item))
                    .font(.system(size: 28))
                    .frame(width: CommandBarLayout.emojiCell, height: CommandBarLayout.emojiCell)
                    .anchorPreference(key: CommandRowFrameKey.self, value: .bounds) { [item.id: $0] }
                    .contentShape(Rectangle())
                    .onTapGesture { CommandBarClick.handle(index, model: model) }
                    .id(item.id)
                    .accessibilityLabel(CommandBarRules.emojiName(item))
                    .accessibilityAddTraits(model.selection == index ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4)
    }
}

/// One 40 pt row (spec 3.5): icon, title with matched characters semibold and the subtitle
/// inline after it, then the accessory (or `⌘n` while ⌘ is held, or the focused inline
/// control), then the kind label.
struct CommandBarRowView: View {
    let item: CommandItem
    let index: Int
    let selected: Bool
    let query: String
    let showsBadge: Bool
    let detailOpen: Bool
    let running: Bool
    let controlFocused: Bool
    let controlValue: Double?
    let choiceIndex: Int?
    var onControlValue: ((Double) -> Void)?
    var onChoice: ((Int) -> Void)?

    var body: some View {
        HStack(spacing: CommandBarLayout.rowGap) {
            CommandIconView(icon: item.icon)
                .frame(width: CommandBarLayout.iconBox, height: CommandBarLayout.iconBox)
                .overlay(alignment: .bottom) {
                    if running {
                        Circle().fill(Color.secondary).frame(width: 4, height: 4).offset(y: 5)
                            .accessibilityLabel("Running")
                    }
                }
            titleLine
            Spacer(minLength: 8)
            trailing
            if showsKindLabel {
                Text(CommandBarRules.kindLabel(item))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, CommandBarLayout.rowPadding)
        .frame(height: CommandBarLayout.rowHeight)
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        if let card = item.preview?.answer { return card.rightValue }
        return item.title
    }

    private var subtitle: String? {
        if let card = item.preview?.answer { return "\(card.leftValue) · \(card.rightCaption)" }
        return item.subtitle
    }

    private var titleLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(highlightedTitle(title, matched: CommandBarRules.matchedOffsets(query: query, title: title)))
                .font(NativeType.rowTitle)
                .lineLimit(1)
                .layoutPriority(1)
            if let subtitle {
                Text(subtitle)
                    .font(NativeType.rowTitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private var showsKindLabel: Bool {
        !detailOpen && item.accessory == nil && !controlFocused && !item.isFallback
    }

    @ViewBuilder private var trailing: some View {
        if controlFocused, let control = item.control {
            CommandInlineControlView(control: control, value: controlValue, choice: choiceIndex,
                                     onValue: onControlValue, onChoice: onChoice)
                .transition(.opacity)
        } else if showsBadge {
            Text("⌘\(index + 1)")
                .font(.callout)
                .foregroundStyle(.secondary)
                .transition(.opacity)
                .accessibilityLabel("Command \(index + 1)")
        } else if let accessory = item.accessory {
            CommandAccessoryView(accessory: accessory)
                .transition(.opacity)
        }
    }
}

/// Draws a `CommandAccessory` (spec 3.5 table).
struct CommandAccessoryView: View {
    let accessory: CommandAccessory

    var body: some View {
        switch accessory {
        case .shortcut(let keys):
            ShortcutText(keys).font(.callout)
        case .text(let text):
            Text(text).font(.caption).monospacedDigit().foregroundStyle(.tertiary).lineLimit(1).fixedSize()
        case .tag(let text, let tint):
            TagLabel(text, tint: tint).fixedSize()
        case .toggle(let on):
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule().fill(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary))
                Circle().fill(.white).padding(1.5).shadow(color: .black.opacity(0.15), radius: 0.5, y: 0.5)
            }
            .frame(width: 26, height: 15)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(on ? "On" : "Off")
        case .level(let value):
            let clamped = min(max(value, 0), 1)
            HStack(spacing: 6) {
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(Color.accentColor).frame(width: 64 * clamped)
                }
                .frame(width: 64, height: 4)
                Text("\(Int((clamped * 100).rounded()))%")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .frame(minWidth: 30, alignment: .trailing)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Level")
            .accessibilityValue("\(Int((clamped * 100).rounded())) percent")
        case .swatch(let hex):
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(TypeTile.color(hex: hex) ?? .clear)
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                    .frame(width: 16, height: 16)
                Text(hex.uppercased()).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        case .countdown(let date):
            Text(timerInterval: Date()...max(date, Date()), countsDown: true)
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .fixedSize()
        case .checkmark:
            Image(systemName: "checkmark")
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel("Current")
        }
    }
}

/// The focused inline control (spec 3.9): a 160 pt native slider or a segmented choice, with an
/// accent focus ring. Keys are handled by the controller; the mouse works too.
struct CommandInlineControlView: View {
    let control: CommandInlineControl
    let value: Double?
    let choice: Int?
    var onValue: ((Double) -> Void)?
    var onChoice: ((Int) -> Void)?

    @Environment(\.commandBarOffscreen) private var offscreen

    var body: some View {
        Group {
            switch control {
            case .slider(let initial, let range, let step, _, let format, _):
                let current = value ?? initial
                HStack(spacing: 8) {
                    Group {
                        if offscreen {
                            drawnSlider(fraction: (current - range.lowerBound) / max(range.upperBound - range.lowerBound, 1e-9))
                        } else {
                            Slider(value: Binding(get: { current }, set: { onValue?($0) }), in: range, step: step)
                                .controlSize(.small)
                        }
                    }
                    .frame(width: CommandBarLayout.sliderWidth)
                    Text(format(current))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .frame(minWidth: 34, alignment: .trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Adjust")
                .accessibilityValue(format(current))
            case .choices(let options, let selected, _):
                Picker("", selection: Binding(get: { choice ?? selected ?? -1 }, set: { onChoice?($0) })) {
                    ForEach(Array(options.enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 2.5))
    }

    /// The small native slider's look, drawn (offscreen renders only).
    private func drawnSlider(fraction: Double) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let x = 8 + (width - 16) * min(max(fraction, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12)).frame(height: 4)
                Capsule().fill(Color.accentColor).frame(width: x, height: 4)
                Circle().fill(.white)
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                    .frame(width: 16, height: 16)
                    .offset(x: x - 8)
            }
            .frame(height: geometry.size.height)
        }
        .frame(height: 18)
    }
}

/// Clicks on a result, the same everywhere in the bar (rows, the answer card, the emoji grid),
/// as in Spotlight: a click selects, a double click opens (so does Return).
///
/// One tap gesture reads the click count of the event. Two stacked tap gestures (count 2, then
/// count 1) made SwiftUI hold every single click until the double-click interval had passed, so
/// a click seemed to do nothing.
@MainActor enum CommandBarClick {
    enum Effect: Equatable { case select, open }

    static func effect(clickCount: Int) -> Effect { clickCount == 2 ? .open : .select }

    /// The click count of the current event, read only from a mouse event (`clickCount` raises
    /// an exception on any other kind).
    static func currentClickCount() -> Int {
        guard let event = NSApp?.currentEvent else { return 1 }
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            return event.clickCount
        default:
            return 1
        }
    }

    static func handle(_ index: Int, model: CommandBarModel, clickCount: Int? = nil) {
        switch effect(clickCount: clickCount ?? currentClickCount()) {
        case .select: model.onSelect?(index)
        case .open:
            model.onSelect?(index)
            model.onRun?(index)
        }
    }
}
