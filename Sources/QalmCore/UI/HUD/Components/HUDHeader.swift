import SwiftUI

/// The state chip in a header: `SYS NORMAL`.
public struct HUDStateChip: Sendable, Equatable {
    public var text: String
    public var state: MetricState

    public init(_ text: String, state: MetricState = .normal) {
        self.text = text
        self.state = state
    }

    /// `SYS NORMAL`, `SYS CAUTION`, `SYS WARNING`.
    public static func system(_ state: MetricState) -> HUDStateChip {
        HUDStateChip("SYS \(state.word)", state: state)
    }
}

/// The header strip (spec 5.6): the ripple mark, `qalm · title` in label style (drawn lowercase),
/// an optional state chip and right-aligned captions (clock, uptime). 32 pt tall, on the panel's
/// frosted surface with a hairline divider under it.
public struct HUDHeader: View {
    public static let height: CGFloat = 32
    public static let prefix = "qalm · "

    public var title: String
    public var stateChip: HUDStateChip?
    public var captions: [String]
    @Environment(\.hudRendering) private var rendering

    public init(title: String, stateChip: HUDStateChip? = nil, captions: [String] = []) {
        self.title = title
        self.stateChip = stateChip
        self.captions = captions
    }

    /// `displayTitle("Telemetry")` is `qalm · telemetry`.
    public static func displayTitle(_ title: String) -> String { prefix + HUDFormat.label(title) }

    public var body: some View {
        let a11y = rendering.accessibility
        HStack(spacing: 8) {
            HUDBrandMark(size: 14)
            Text(Self.prefix + title)
                .font(HUDFont.label)
                .tracking(HUDFont.labelTracking)
                .textCase(HUDFont.labelCase)
                .foregroundStyle(HUDColor.textPrimary)
                .lineLimit(1)
            if let stateChip {
                HUDChip(stateChip.text, state: stateChip.state)
            }
            Spacer(minLength: 8)
            ForEach(Array(captions.enumerated()), id: \.offset) { _, caption in
                Text(caption)
                    .font(HUDFont.micro)
                    .tracking(HUDFont.microTracking)
                    .foregroundStyle(HUDColor.textTertiary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, HUDMetrics.cardPadding)
        .frame(height: Self.height)
        .overlay(alignment: .bottom) {
            Rectangle().fill(HUDColor.divider(a11y)).frame(height: HUDMetrics.hairline)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The 22 pt footer (spec 5.5): context on the left in micro tertiary text
/// (`SRC IOKit · 1.0 Hz · 600/600`), key hints as keycaps on the right.
public struct HUDStatusLine: View {
    public var context: String
    public var keyHints: [HUDKeyHint]
    @Environment(\.hudRendering) private var rendering

    public init(context: String, keyHints: [HUDKeyHint] = []) {
        self.context = context
        self.keyHints = keyHints
    }

    public var body: some View {
        let a11y = rendering.accessibility
        HStack(spacing: 8) {
            Text(context)
                .font(HUDFont.micro)
                .foregroundStyle(HUDColor.textTertiary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            ForEach(keyHints) { hint in
                HStack(spacing: 4) {
                    HStack(spacing: 2) {
                        ForEach(Array(hint.keys.enumerated()), id: \.offset) { _, key in HUDKeycap(key, compact: true) }
                    }
                    Text(hint.action)
                        .font(HUDFont.micro)
                        .foregroundStyle(HUDColor.textTertiary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, HUDMetrics.cardPadding)
        .frame(height: HUDMetrics.statusLineHeight)
        .overlay(alignment: .top) {
            Rectangle().fill(HUDColor.divider(a11y)).frame(height: HUDMetrics.hairline)
        }
    }
}

/// One key hint in a status line: `⌃⌘ + Space` with its action `Open`.
public struct HUDKeyHint: Identifiable, Sendable, Equatable {
    public var keys: [String]
    public var action: String
    public var id: String { keys.joined() + "/" + action }

    public init(keys: [String], action: String) {
        self.keys = keys
        self.action = action
    }
}
