import Foundation

/// Every surface in docs/UI-REDESIGN-PRD.md section 5, plus the desktop lens (section 6) and the
/// component kit sheets (section 4). The raw value is the surface id used in file names
/// (`<theme>/<id>/<id>-<state>-<variant>.png`) and in `QALM_RENDER_ONLY`.
///
/// Each case knows its owning test target (the only target that may register renders for it),
/// its tag in this branch, its required states (the redesign target set from section 5 and the
/// phase table in 11.4; the first state is the main state), and whether a baseline render of
/// today's surface is expected (P0 agent gate).
public enum SurfaceID: String, CaseIterable, Sendable, Hashable, Codable {
    case menu, readout, island, notices, commandbar, windows, control, clipboard, claude, selection
    case time, scale, telemetry, autopilot, autopilotQuiet, capture, automations
    case settings, onboarding, cheat, whatsNew, scripts
    case desktopLens, kit

    /// How a surface is treated in this branch (section 5 tags).
    public enum Tag: String, Sendable {
        /// Re-laid-out in this branch: every state, default theme, dark and light; main state also
        /// in increase contrast and reduce transparency.
        case full
        /// New tokens and frame only: main state, default theme, dark and light.
        case skin
        /// Autopilot surfaces, owned by another session; nothing in this branch renders them.
        case followUp
    }

    /// Whether `scripts/render.sh --baseline` must produce a render of today's surface.
    public enum Baseline: Sendable, Equatable {
        case expected
        /// No baseline, with the reason (shown by the manifest check and the contact sheet).
        case none(String)
    }

    /// The test target that owns this surface's renders and registration list.
    public var owner: String {
        switch self {
        case .menu, .settings, .onboarding, .cheat, .whatsNew: "QalmShellTests"
        case .readout, .island: "QalmIslandTests"
        case .notices, .commandbar, .desktopLens, .kit: "QalmCoreTests"
        case .windows: "QalmWindowsTests"
        case .control: "QalmControlTests"
        case .clipboard: "QalmClipboardTests"
        case .claude, .selection: "QalmClaudeTests"
        case .time: "QalmTimeTests"
        case .scale: "QalmScaleTests"
        case .telemetry: "QalmTelemetryTests"
        case .autopilot, .autopilotQuiet: "QalmAutopilotUITests"
        case .capture: "QalmCaptureTests"
        case .automations: "QalmAutomationsTests"
        case .scripts: "QalmLauncherTests"
        }
    }

    public var tag: Tag {
        switch self {
        case .menu, .readout, .island, .notices, .commandbar, .control, .clipboard, .claude, .selection,
             .telemetry, .desktopLens, .kit: .full
        case .autopilot, .autopilotQuiet: .followUp
        default: .skin
        }
    }

    /// The states the redesign must render (section 5 "States" lines and the 11.4 phase rows).
    /// The first is the main state.
    public var requiredStates: [String] {
        switch self {
        case .menu: ["open"]
        case .readout: ["full", "compact", "glyph", "caution"]
        case .island: ["idle-expanded", "volume-peek", "volume-expanded", "charging-peek", "timer", "agent"]
        case .notices: ["notice", "stacked"]
        case .commandbar: ["suggestions", "results-detail", "answer", "no-results", "loading", "provider-error",
                           "action-panel", "emoji"]
        case .windows: ["picker", "switcher-grid", "switcher-list", "ghost", "no-windows", "needs-permission"]
        case .control: ["main", "failure", "single-display"]
        case .clipboard: ["text", "image", "empty", "no-results", "paused", "undo-toast"]
        case .claude: ["conversation", "empty", "no-key", "streaming", "approval", "cut-off", "usage"]
        case .selection: ["changes", "choosing", "working", "failed"]
        case .time: ["timers", "setter", "stopwatch", "schedule", "schedule-needs-permission", "focus"]
        case .scale: ["main", "no-contact", "over-range", "relative-fallback", "calibrating", "paused"]
        case .telemetry: ["overview", "overview-stale", "overview-frozen", "sensor-missing"]
        case .autopilot: ["running", "empty", "waiting", "finished", "failed"]
        case .autopilotQuiet: ["plan", "request", "first-run", "grant"]
        case .capture: ["ocr", "colour-picker", "snippets", "needs-permission"]
        case .automations: ["list", "empty", "untrusted"]
        case .settings: ["general", "appearance", "desktop", "permissions"]
        case .onboarding: ["welcome"]
        case .cheat: ["main"]
        case .whatsNew: ["notice", "diagnostics"]
        case .scripts: ["output", "live"]
        case .desktopLens: ["default-day", "next-event"]
        case .kit: ["containers", "controls", "lists", "data", "agent", "feedback"]
        }
    }

    public var mainState: String { requiredStates[0] }

    /// States that belong to the owner's review set (before-and-after pairs in section 10.4):
    /// rendered in every built-in theme.
    public var reviewStates: Set<String> {
        switch self {
        case .commandbar: ["suggestions", "answer", "results-detail"]
        case .claude: ["conversation", "streaming"]
        case .selection: ["changes"]
        case .telemetry: ["overview"]
        case .island: ["idle-expanded", "volume-peek"]
        case .clipboard: ["text", "image"]
        case .control: ["main", "failure"]
        case .desktopLens: ["next-event", "default-day"]
        case .menu: ["open"]
        default: []
        }
    }

    public var baseline: Baseline {
        switch self {
        case .autopilot, .autopilotQuiet: .none("Autopilot surfaces are owned by another session (PRD 11.1)")
        case .desktopLens: .none("new in this branch (P5); nothing exists today")
        case .kit: .none("the component kit is new in this branch (P2a, P2b)")
        default: .expected
        }
    }

    /// Surfaces a test target owns.
    public static func owned(by target: String) -> [SurfaceID] {
        allCases.filter { $0.owner == target }
    }
}
