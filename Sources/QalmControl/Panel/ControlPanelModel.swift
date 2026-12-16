import Foundation
import Observation
import QalmCore
import SwiftUI

/// What the control panel reads and writes: the four controllers Control already has, and
/// nothing else (design spec 5.1, 9). No write here goes past them.
@MainActor struct ControlPanelServices {
    var audio: AudioController
    var keepAwake: KeepAwakeController
    var dimming: DimmingController
    var system: SystemActions
    var settings: any SettingsStoring
    /// Read when the panel opens, so a hub swapped while closed is never held.
    var sensors: @MainActor () -> any SensorHubProviding
    var commandBar: any CommandBarHosting
    var isEnabled: @MainActor (ControlPart) -> Bool
    var isDarkMode: @MainActor () -> Bool
    var now: @MainActor () -> Date
    /// Width / height of a display, for the dimming glyphs.
    var aspect: @MainActor (UInt32) -> CGFloat = DimProvider.screenAspect
    /// How long a status stays; tests pass one that returns at once.
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
}

/// An observable snapshot of the four controllers for the control panel. Every write goes to a
/// controller and is followed by a re-read of the real value, so nothing stays optimistic: a
/// refused write shows its message in the action bar for 4 s and the control springs back.
@MainActor @Observable final class ControlPanelModel {
    enum Focus: Hashable, Sendable {
        case volume, mute, output(String), input, micMute
        case keepAwake, duration, untilTime, displayToo
        case dim(UInt32)
        case system(SystemAction)
    }

    struct DimRow: Identifiable, Equatable {
        let display: DimDisplay
        let level: Int
        var id: UInt32 { display.id }
    }

    /// Live leaves the panel follows while visible (the audio probe is event-driven: no timer).
    static let liveMetrics: Set<MetricID> = ["audio.output.volume", "audio.output.muted", "audio.output.device",
                                             "audio.input.device", "audio.input.muted"]
    static let failureDuration: Duration = .seconds(4)
    static let systemOrder: [SystemAction] = [.toggleDarkMode, .lock, .sleep, .emptyTrash]

    // MARK: Snapshot

    private(set) var parts: [ControlPart] = []
    private(set) var volume: Double?
    private(set) var outputMuted = false
    private(set) var outputs: [AudioDevice] = []
    private(set) var currentOutput: UInt32?
    private(set) var inputs: [AudioDevice] = []
    private(set) var currentInput: UInt32?
    private(set) var micMuted = false
    private(set) var transport: String?
    private(set) var keepAwake: KeepAwakeController.State = .off
    private(set) var displayToo = true
    /// The selected duration segment; "Until off" until the user picks another.
    private(set) var durationIndex = KeepAwakeDurations.untilOffIndex
    /// The time of day the "Until…" segment holds to (its hour and minute are what count).
    private(set) var untilTime = Date()
    /// The end of the last "15 min" / "1 h" hold this panel started; any other timed hold shows
    /// as "Until…" at its real end.
    @ObservationIgnored private var panelTimedEnd: Date?
    private(set) var dimRows: [DimRow] = []
    private(set) var isDark = false
    private(set) var status: ActionBarStatus?
    var focus: Focus?
    private(set) var isOpen = false
    /// Bumped by every re-read after a refused write; the view animates on it (`settle`).
    private(set) var springBack = 0

    // MARK: Wiring

    @ObservationIgnored let services: ControlPanelServices
    /// Asks the owner to close the panel (Esc, a system action that needs the user's app).
    @ObservationIgnored var onRequestClose: (@MainActor () -> Void)?
    /// The user pressed Esc: the owner closes the panel the way a user does (fade, focus back).
    @ObservationIgnored var onRequestDismiss: (@MainActor () -> Void)?
    /// Close and open the command bar with this text.
    @ObservationIgnored var onHandOff: (@MainActor (String) -> Void)?
    @ObservationIgnored private var hubToken: ObservationToken?
    @ObservationIgnored private var statusTask: Task<Void, Never>?

    init(services: ControlPanelServices) {
        self.services = services
    }

    var hasSubscription: Bool { hubToken != nil }

    // MARK: Lifecycle

    /// Panel shown: subscribe to the live leaves (audio only) and read everything. Focus starts
    /// on the first control of `part`, else the first control.
    func open(part: ControlPart? = nil) {
        if !isOpen {
            isOpen = true
            if services.isEnabled(.audio) {
                hubToken = services.sensors().subscribe(Self.liveMetrics, demand: .live) { [weak self] _ in
                    self?.reload()
                }
            }
        }
        reload()
        if durationIndex != Self.atTimeIndex { untilTime = Self.defaultUntilTime(after: services.now()) }
        let order = focusOrder
        focus = part.flatMap { p in order.first { Self.part(of: $0) == p } } ?? order.first
    }

    static func part(of focus: Focus) -> ControlPart {
        switch focus {
        case .volume, .mute, .output, .input, .micMute: .audio
        case .keepAwake, .duration, .untilTime, .displayToo: .keepAwake
        case .dim: .dim
        case .system: .system
        }
    }

    /// Panel hidden: drop the subscription and the status timer; keep nothing live.
    func close() {
        hubToken?.cancel()
        hubToken = nil
        statusTask?.cancel()
        statusTask = nil
        status = nil
        focus = nil
        isOpen = false
    }

    /// A controller's `onChange` (forwarded by the feature); ignored while closed.
    func controllerChanged() {
        guard isOpen else { return }
        reload()
    }

    /// Re-reads every controller.
    func reload() {
        let enabled = ControlPart.panelOrder.filter { services.isEnabled($0) }
        parts = enabled
        let audio = services.audio
        if enabled.contains(.audio) {
            volume = audio.outputVolumePercent.map(Double.init)
            outputMuted = audio.isOutputMuted
            outputs = audio.devices(.output)
            currentOutput = audio.currentDevice(.output)?.id
            inputs = audio.devices(.input)
            currentInput = audio.currentDevice(.input)?.id
            micMuted = audio.isMicMuted
            transport = services.sensors().latest("audio.output.transport")?.value.text
        }
        keepAwake = services.keepAwake.state
        switch keepAwake {
        case .on(let display, let until):
            displayToo = display
            if let until {
                // Keep "15 min" / "1 h" only for the hold this panel started with it.
                if until != panelTimedEnd || durationIndex >= KeepAwakeDurations.untilOffIndex {
                    durationIndex = Self.atTimeIndex
                    untilTime = until
                }
            } else {
                durationIndex = KeepAwakeDurations.untilOffIndex
            }
        case .off:
            displayToo = services.settings.get(.controlKeepAwakeDisplay)
        }
        dimRows = enabled.contains(.dim)
            ? services.dimming.displays().map { DimRow(display: $0, level: services.dimming.level(of: $0.id)) }
            : []
        isDark = services.isDarkMode()
        if let focus, !focusOrder.contains(focus) { self.focus = focusOrder.first }
    }

    // MARK: Sound

    func setVolume(_ percent: Double) {
        let old = volume ?? 0
        let new = AudioController.clampPercent(percent)
        if CommandInlineControl.crossesDetent(from: old, to: new, detents: AudioProvider.volumeDetents) {
            Haptics.tick(.levelChange)
        }
        finish(services.audio.setVolume(percent: new))
    }

    func setOutputMuted(_ muted: Bool) { finish(services.audio.setOutputMuted(muted)) }

    func selectOutput(_ device: AudioDevice) { finish(services.audio.select(device, .output)) }

    func selectInput(_ device: AudioDevice) { finish(services.audio.select(device, .input)) }

    func setMicMuted(_ muted: Bool) { finish(services.audio.setMicMuted(muted)) }

    private func finish(_ outcome: AudioController.Outcome) {
        if case .failed(let message) = outcome { fail(message) }
        reloadAfterWrite(failed: outcome.isFailure)
    }

    // MARK: Keep awake

    /// The panel's segments: the shared durations plus "Until…" (a time of day).
    static let durationOptions = KeepAwakeDurations.options + ["Until…"]
    static let atTimeIndex = KeepAwakeDurations.options.count
    /// How far ←/→ move the "Until…" time.
    static let untilTimeStep: TimeInterval = 15 * 60

    func setKeepAwake(_ on: Bool) {
        if on {
            let end = endDate(for: durationIndex)
            panelTimedEnd = durationIndex < KeepAwakeDurations.untilOffIndex ? end : nil
            start(display: displayToo, until: end)
        } else {
            services.keepAwake.release(.user)
            reloadAfterWrite(failed: false)
        }
    }

    func pickDuration(_ index: Int) {
        guard Self.durationOptions.indices.contains(index) else { return }
        durationIndex = index
        let end = endDate(for: index)
        panelTimedEnd = index < KeepAwakeDurations.untilOffIndex ? end : nil
        start(display: displayToo, until: end)
    }

    /// The "Until…" time changed: hold to its next occurrence (later today, else tomorrow).
    func setUntilTime(_ time: Date) {
        untilTime = time
        durationIndex = Self.atTimeIndex
        panelTimedEnd = nil
        start(display: displayToo, until: endDate(for: Self.atTimeIndex))
    }

    /// The end date segment `index` asks for now; nil holds until turned off.
    func endDate(for index: Int) -> Date? {
        guard index == Self.atTimeIndex else { return KeepAwakeDurations.until(index, from: services.now()) }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: untilTime)
        return DurationParser.nextOccurrence(hour: parts.hour ?? 0, minute: parts.minute ?? 0, after: services.now())
    }

    /// "Until 17:00", or "Until 17:00 tomorrow" when the end is not today.
    func endText(_ until: Date) -> String {
        let time = until.formatted(date: .omitted, time: .shortened)
        return "Until \(time)" + Self.dayWord(until, now: services.now())
    }

    /// "" for today, " tomorrow" for the next day, else " Fri" or " Dec 14" (a week or more away).
    static func dayWord(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 1
        if days <= 1 { return " tomorrow" }
        let base = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        return " " + date.formatted(days < 7 ? base.weekday(.abbreviated) : base.month(.abbreviated).day())
    }

    /// ←/→ on the "Until…" time: 15 minutes per press; ← stops at the first step after now
    /// instead of wrapping round to tomorrow.
    private func stepUntilTime(_ steps: Int) {
        let now = services.now()
        guard let current = endDate(for: Self.atTimeIndex) else { return }
        var next = current.addingTimeInterval(Double(steps.signum()) * Self.untilTimeStep)
        if next <= now {
            let step = Self.untilTimeStep
            next = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / step).rounded(.down) * step + step)
        }
        if next != current { setUntilTime(next) }
    }

    /// The next whole hour at least 30 minutes away: a sensible first "Until…" time.
    static func defaultUntilTime(after now: Date, calendar: Calendar = .current) -> Date {
        calendar.nextDate(after: now.addingTimeInterval(30 * 60), matching: DateComponents(minute: 0, second: 0),
                          matchingPolicy: .nextTime) ?? now.addingTimeInterval(3600)
    }

    /// Writes qalm's own `control.keepAwake.display` setting; a running hold is restarted with it.
    func setDisplayToo(_ on: Bool) {
        services.settings.set(.controlKeepAwakeDisplay, on)
        if case .on(_, let until) = services.keepAwake.state {
            start(display: on, until: until, quietPast: true)
        } else {
            reloadAfterWrite(failed: false)
        }
    }

    private func start(display: Bool, until: Date?, quietPast: Bool = false) {
        let message: String?
        switch services.keepAwake.start(display: display, until: until) {
        case .started: message = nil
        case .alreadyPast: message = quietPast ? nil : "That time has already passed"
        case .batteryLow(let percent): message = "Battery at \(percent)%: keep awake stops at this level"
        case .failed: message = "macOS would not keep the Mac awake"
        }
        if let message { fail(message) }
        reloadAfterWrite(failed: message != nil)
    }

    // MARK: Dimming

    func setDim(_ level: Double, on display: DimDisplay) {
        let outcome = services.dimming.set(Int(level.rounded()), on: display)
        if case .failed(let message) = outcome { fail(message) }
        reloadAfterWrite(failed: outcome.isFailure)
    }

    // MARK: System

    /// Dark mode runs with the panel open and reports here. Lock, Sleep and Empty Trash need the
    /// user's app (and Empty Trash its confirmation), so the panel closes first and the command
    /// bar path reports their problems with its notices and permission links.
    func perform(_ action: SystemAction) async {
        guard parts.contains(.system) else { return }
        if action == .toggleDarkMode {
            let result = await services.system.perform(.toggleDarkMode, confirmDestructive: true)
            if case .failed(let title, _, _) = result { fail(title) }
            await Task.yield()           // the appearance change lands on the next turn
            reloadAfterWrite(failed: result.isFailure)
            return
        }
        onRequestClose?()
        await services.system.run(action, host: services.commandBar)
    }

    // MARK: Status

    /// Shows a refused action's message in red with the state symbol for 4 s.
    func fail(_ message: String) {
        statusTask?.cancel()
        let shown = ActionBarStatus.failure(message)
        status = shown
        let sleep = services.sleep
        statusTask = Task { [weak self] in
            try? await sleep(Self.failureDuration)
            guard !Task.isCancelled, let self, self.status == shown else { return }
            self.status = nil
        }
    }

    /// The view animates `springBack` with `settle` (Reduce Motion aware), so a refused value
    /// glides back to the real one.
    private func reloadAfterWrite(failed: Bool) {
        if failed { springBack += 1 }
        reload()
    }

    // MARK: Focus and keys

    /// Focusable controls, top to bottom, as drawn.
    var focusOrder: [Focus] {
        var order: [Focus] = []
        for part in parts {
            switch part {
            case .audio:
                if volume != nil { order.append(.volume) }
                order.append(.mute)
                order += outputs.map { .output($0.uid) }
                if !inputs.isEmpty { order += [.input, .micMute] }
            case .keepAwake:
                order += [.keepAwake, .duration]
                if durationIndex == Self.atTimeIndex { order.append(.untilTime) }
                order.append(.displayToo)
            case .dim:
                order += dimRows.map { .dim($0.id) }
            case .system:
                order += Self.systemOrder.map { .system($0) }
            }
        }
        return order
    }

    /// Runs a key. A system action runs in a task, returned so tests can await it.
    @discardableResult func handle(_ key: ControlPanelKey) -> Task<Void, Never>? {
        switch key {
        case .move(let delta): moveFocus(delta)
        case .adjust(let steps): adjust(steps)
        case .activate: return activate()
        case .close: (onRequestDismiss ?? onRequestClose)?()
        case .handOff(let text): onHandOff?(text)
        }
        return nil
    }

    private func moveFocus(_ delta: Int) {
        let order = focusOrder
        guard !order.isEmpty else { return }
        guard let focus, let index = order.firstIndex(of: focus) else {
            self.focus = delta >= 0 ? order.first : order.last
            return
        }
        self.focus = order[min(max(index + delta, 0), order.count - 1)]
    }

    private func adjust(_ steps: Int) {
        switch focus {
        case .volume:
            guard let volume else { return }
            setVolume(CommandInlineControl.adjusted(volume, by: Double(steps), step: AudioProvider.volumeStep, in: 0...100))
        case .dim(let id):
            guard let row = dimRows.first(where: { $0.id == id }) else { return }
            setDim(CommandInlineControl.adjusted(Double(row.level), by: Double(steps), step: Double(DimmingFeature.step),
                                                 in: 0...100), on: row.display)
        case .duration:
            let next = min(max(durationIndex + steps.signum(), 0), Self.durationOptions.count - 1)
            if next != durationIndex { pickDuration(next) }
        case .untilTime:
            stepUntilTime(steps)
        case .input:
            guard let index = inputs.firstIndex(where: { $0.id == currentInput }) ?? inputs.indices.first else { return }
            let next = min(max(index + steps.signum(), 0), inputs.count - 1)
            if next != index || currentInput == nil { selectInput(inputs[next]) }
        case .system(let action):
            guard let index = Self.systemOrder.firstIndex(of: action) else { return }
            focus = .system(Self.systemOrder[min(max(index + steps.signum(), 0), Self.systemOrder.count - 1)])
        default:
            break
        }
    }

    private func activate() -> Task<Void, Never>? {
        switch focus {
        case .mute: setOutputMuted(!outputMuted)
        case .output(let uid):
            if let device = outputs.first(where: { $0.uid == uid }) { selectOutput(device) }
        case .micMute: setMicMuted(!micMuted)
        case .keepAwake: setKeepAwake(!keepAwake.isOn)
        case .duration: pickDuration(durationIndex)
        case .untilTime: setUntilTime(untilTime)
        case .displayToo: setDisplayToo(!displayToo)
        case .dim(let id):
            guard let row = dimRows.first(where: { $0.id == id }) else { return nil }
            setDim(row.level > 0 ? 0 : Double(services.dimming.lastLevel), on: row.display)
        case .system(let action): return Task { await perform(action) }
        case .volume, .input, nil: break
        }
        return nil
    }

    // MARK: Action bar

    /// "Sound · Volume" for the focused control.
    var focusTitle: String? {
        switch focus {
        case .volume: "Sound · Volume"
        case .mute: "Sound · Mute"
        case .output(let uid): "Sound · \(outputs.first { $0.uid == uid }?.name ?? "Output")"
        case .input: "Sound · Microphone"
        case .micMute: "Sound · Mute microphone"
        case .keepAwake: "Keep awake"
        case .duration: "Keep awake · Duration"
        case .untilTime: "Keep awake · Until"
        case .displayToo: "Keep awake · Screen on too"
        case .dim(let id): "Dimming · \(dimRows.first { $0.id == id }?.display.name ?? "Display")"
        case .system(let action): action == .toggleDarkMode ? "Dark mode" : SystemModule.label(action)
        case nil: nil
        }
    }

    var focusHints: [KeyHint] {
        let esc = KeyHint(keys: ["esc"], action: "Close")
        switch focus {
        case .volume, .dim, .duration, .untilTime, .input: return [KeyHint(keys: ["←", "→"], action: "Adjust"), esc]
        case .system, .output: return [KeyHint(keys: ["↩"], action: "Press"), esc]
        case .mute, .micMute, .keepAwake, .displayToo: return [KeyHint(keys: ["Space"], action: "Toggle"), esc]
        case nil: return [esc]
        }
    }
}

extension ControlPart {
    /// Module order in the panel.
    static let panelOrder: [ControlPart] = [.audio, .keepAwake, .dim, .system]
}

extension AudioController.Outcome {
    var isFailure: Bool { if case .failed = self { true } else { false } }
}

extension DimmingController.Outcome {
    var isFailure: Bool { if case .failed = self { true } else { false } }
}

extension SystemResult {
    var isFailure: Bool { if case .failed = self { true } else { false } }
}
