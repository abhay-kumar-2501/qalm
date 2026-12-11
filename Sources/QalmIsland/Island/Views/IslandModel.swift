import AppKit
import CoreGraphics
import Foundation
import Observation
import QalmCore

/// A pinned metric shown while nothing else is happening: its compact text and the state that colors it.
struct IslandMetricGlyph: Sendable, Equatable {
    var text: String
    var state: MetricState
}

/// An action in the expanded Island: one of the primary's actions or a registered verb.
struct IslandQuickAction: Identifiable {
    let id: String
    let title: String
    /// Drawn before the title; nil: the title alone (a notice's buttons have no symbol, V3).
    let symbol: String?
    /// Drawn filled: a notice's primary action (V3).
    var prominent: Bool
    /// A toggle's state (keep awake): filled while on, and read out as On or Off (V5); nil for a
    /// plain button.
    var isOn: Bool?
    let run: @MainActor () -> Void

    init(id: String, title: String, symbol: String?, prominent: Bool = false, isOn: Bool? = nil,
         run: @escaping @MainActor () -> Void) {
        self.id = id
        self.title = title
        self.symbol = symbol.flatMap { $0.isEmpty ? nil : $0 }
        self.prominent = prominent
        self.isOn = isOn
        self.run = run
    }

    /// Filled: the primary action, or a toggle that is on.
    var isFilled: Bool { prominent || isOn == true }
}

/// The color role of a symbol: white unless it carries a meaning macOS also gives it.
enum IslandTone: Sendable, Equatable {
    case plain, caution, warning, camera

    init(_ tint: HUDTint) {
        switch tint {
        case .caution: self = .caution
        case .warning: self = .warning
        default: self = .plain
        }
    }
}

/// How one activity reads on the Island: a symbol, a value, an optional level bar, and the
/// lines the expanded Island adds. Derived from the activity alone (pure).
struct IslandFace: Sendable, Equatable {
    enum Value: Sendable, Equatable {
        case none
        case text(String)
        case countdown(until: Date)
        case stopwatch(since: Date)
    }

    var symbol: String
    var tone: IslandTone
    var value: Value
    /// 0...1: a level bar (volume, brightness).
    var level: Double?
    /// 0...1: a ring round the symbol (charging, a running timer).
    var progress: Double?
    var title: String
    /// The one line under the title when expanded.
    var subtitle: String?
    /// Secondary text after the value ("1:20" to full).
    var detail: String?
    /// One more line when expanded (adapter, draw, cycles, health).
    var extraLine: String?
    /// Drawn as the custom battery instead of an SF Symbol.
    var battery: IslandBatteryState?
    /// How the battery enters when this face appears: the charge sweep on connect, the unplug
    /// fade on disconnect (`IslandEntranceMotion` decides what plays, Reduce Motion included).
    var batteryEntrance: IslandBatteryEntrance = .none
    /// The wings draw a level waveform in `appBundleID`'s color instead of the value (music).
    var waveform = false
    /// Music: the player's output runs. False while it is paused (the bars rest flat).
    var playing = true
    /// Drawn as this app's icon instead of the SF Symbol (the app playing audio).
    var appBundleID: String?
    /// The music face's details key (`IslandNowPlayingDetails.detail(for:)`): the app's bundle ID,
    /// or web audio's.
    var mediaKey: String?
    /// A music face: drawn as its album cover when the system or an adapter knows it (its icon at
    /// the cover's size until then), and planned at that width whatever is known, so the wings
    /// never resize when the cover arrives. Any player: the system reports covers for every app.
    var showsCover: Bool { waveform && mediaKey != nil }
    /// A mic, camera or call face: drawn as the icon of the app using it, when known
    /// (`IslandAppPresence`), in the left wing; the live element stays on the right.
    var privacyActivityID: String?
    /// The value before it was shortened for a wing (`IslandText.wingText`): the pill, which has
    /// room, shows this one.
    var fullValue: String?
    /// A notice: the title is the primary line and the subtitle a message that wraps (up to
    /// `IslandConstants.maxMessageLines` lines) instead of a value.
    var isNotice = false
    /// The value is a device's name (the output device): a wing shows it without its owner, or
    /// only the symbol when even that is too long (V6).
    var valueIsName = false
    /// A volume readout's output device when it is not the built-in one (the activity's "Output"
    /// row).
    var levelDevice: String?
    /// A level's "+" / "−" press mark, or "max" at the top (`IslandLevels`); a fixed slot in the
    /// right wing, so it coming and going never moves the wings.
    var levelMark: IslandLevelMark?
    /// The device's short name as the left wing draws it after the glyph ("AirPods Pro"), when it
    /// fits a live wing (`compactForWings`); the right wing keeps the level and its bar.
    var wingDevice: String?

    init(symbol: String, tone: IslandTone, value: Value, level: Double? = nil, progress: Double? = nil,
         title: String, subtitle: String? = nil) {
        self.symbol = symbol
        self.tone = tone
        self.value = value
        self.level = level
        self.progress = progress
        self.title = title
        self.subtitle = subtitle
    }

    /// The battery face: custom glyph, exact percentage, time to full or remaining, state.
    /// `compact` (the default: the closed Island beside the notch) is one short value, "96%",
    /// with no second line, so the charging peek stays as compact as a volume readout; the
    /// expanded Island asks for the full face (`compact: false`).
    static func battery(_ state: IslandBatteryState, title: String, entrance: IslandBatteryEntrance = .none,
                        compact: Bool = true) -> IslandFace {
        var face = IslandFace(symbol: "battery.100percent", tone: .plain, value: .text(state.percentText ?? "--"),
                              title: title, subtitle: state.stateText)
        face.detail = compact ? nil : state.timeText
        face.extraLine = state.detailLine
        face.battery = state
        face.batteryEntrance = entrance
        return face
    }

    init(_ activity: Activity) {
        symbol = activity.glyph.symbol.isEmpty ? "circle.fill" : activity.glyph.symbol
        tone = activity.kind == .privacy && activity.glyph.tint == .normal ? .camera : IslandTone(activity.glyph.tint)
        progress = activity.glyph.progress
        title = activity.title
        appBundleID = IslandMediaSource.bundleID(fromActivityID: activity.id)
        if activity.kind == .privacy { privacyActivityID = activity.id }
        waveform = activity.kind == .nowPlaying
        if waveform { mediaKey = IslandMediaSource.mediaKey(fromActivityID: activity.id) }
        playing = !(waveform && activity.readout == .text(IslandMediaSource.pausedText))
        if activity.readout == .none, activity.kind == .notice || IslandRanking.isNoticeID(activity.id) {
            // A notice with a message and no value (NoticeCenter's form): never in the value slot
            // (that holds short values such as "96%"); the title, then the message wrapped.
            // Notice-kind activities with a value ("Copied", script Done) keep the usual layout.
            isNotice = true
            level = nil
            value = .none
            let message = activity.subtitle.flatMap { $0.isEmpty ? nil : $0 }
            subtitle = message ?? activity.rows.first.map { "\($0.label) \($0.value)" }
            return
        }
        let subtitle = activity.subtitle.flatMap { $0.isEmpty ? nil : $0 }
        let firstRow = activity.rows.first.map { "\($0.label) \($0.value)" }
        switch activity.readout {
        case .level(let fraction):
            let level = min(max(fraction, 0), 1)
            self.level = level
            // The exact value travels in the subtitle ("62%", "412 nits", "Muted").
            value = .text(subtitle ?? Self.percent(level))
            let shownRows = activity.rows.filter { $0.label != IslandLevels.markRowLabel }
            self.subtitle = shownRows.first?.value
            levelDevice = shownRows.first { $0.label == Self.outputRowLabel }?.value
            levelMark = activity.rows.first { $0.label == IslandLevels.markRowLabel }
                .flatMap { IslandLevelMark(rawValue: $0.value) }
        case .text(let text):
            level = nil
            value = .text(text)
            self.subtitle = subtitle ?? firstRow
        case .countdown(let until):
            level = nil
            value = .countdown(until: until)
            self.subtitle = subtitle ?? firstRow
        case .stopwatch(let since):
            level = nil
            value = .stopwatch(since: since)
            self.subtitle = subtitle ?? firstRow
        case .none:
            level = nil
            // A name (output device, Bluetooth device) reads as the value.
            value = subtitle.map { .text($0) } ?? .none
            valueIsName = subtitle != nil
            self.subtitle = subtitle == nil ? firstRow : activity.rows.dropFirst().first.map { "\($0.label) \($0.value)" }
        }
    }

    /// "62%": no space, as macOS writes a level.
    static func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }

    /// The row label a volume readout gives a device that is not the built-in output.
    static let outputRowLabel = "Output"

    /// This face as a wing shows it: a text value cut to a few characters, in sentence case. A
    /// device name drops its owner ("Alex's AirPods Pro" reads "AirPods"), and when even its
    /// first word would be cut the wing shows the symbol alone (V6).
    @MainActor func compactForWings() -> IslandFace {
        guard case .text(let text) = value else { return self }
        if level != nil { return levelForWings(text) }
        var short = IslandText.wingText(valueIsName ? IslandText.withoutOwner(text) : text)
        if valueIsName, short.hasSuffix("…") { short = "" }
        guard short != text else { return self }
        var face = self
        face.fullValue = text
        face.value = short.isEmpty ? .none : .text(short)
        return face
    }

    /// A level as its wings show it: the value never cut ("≈ 312 nits", "62%", "Muted"); a device
    /// that is not the built-in output named after the glyph in the left wing, without its owner
    /// ("AirPods Pro"), or by its first word, when that fits a live wing; otherwise the glyph
    /// alone (the full name is in the card).
    @MainActor private func levelForWings(_ text: String) -> IslandFace {
        guard let device = levelDevice.map(IslandText.withoutOwner), !device.isEmpty else { return self }
        let budget = IslandPlanner.liveWingRange.upperBound - 2 * IslandConstants.wingPadding
        let glyph = IslandSymbolView.width(battery: battery != nil)
        let firstWord = device.split(separator: " ").first.map(String.init) ?? device
        for name in [device, firstWord] where glyph + IslandConstants.symbolGap + IslandText.deviceWidth(name) <= budget {
            var face = self
            face.wingDevice = name
            return face
        }
        return self
    }

    /// The text the pill draws as its value: the full one when there is room.
    var pillValue: Value { fullValue.map { .text($0) } ?? value }

    /// The pill's label beside the value, only when it says something the value does not (B7):
    /// never the same word twice ("Keeping awake" over "Awake"), and none when the two would not
    /// fit the pill together, so the value is never cut (V6).
    @MainActor func pillTitle(width: CGFloat = IslandConstants.pillWidth) -> String? {
        guard !title.isEmpty else { return nil }
        if case .text(let text) = pillValue {
            let a = title.lowercased(), b = text.lowercased()
            if a.contains(b) || b.contains(a) { return nil }
        }
        // The pill's row: padding, the symbol, then title, spacer (4) and value, 8 pt apart.
        let chrome: CGFloat = 2 * 12 + 3 * 8 + 4
        var used: CGFloat = chrome + IslandSymbolView.width(battery: battery != nil, music: showsCover)
        used += IslandText.width(title, size: IslandConstants.minimumFontSize)
        used += IslandText.valueWidth(pillValue)
        if let detail { used += 8 + IslandText.width(detail, size: IslandConstants.minimumFontSize) }
        return used <= width ? title : nil
    }
}

/// Another running activity, listed under the primary in the expanded Island (B8).
struct IslandTrayRow: Identifiable {
    let id: String
    let face: IslandFace
    let actions: [IslandQuickAction]
}

/// What every Island on every display shows. Views observe it; the controller writes it.
@MainActor @Observable final class IslandContentModel {
    var presentation: IslandPresentation = .idle
    /// A metric pinned to the Island from Telemetry (`island.rightGlyph = .metric`), shown while idle.
    var pinnedMetric: IslandMetricGlyph?
    /// The menu bar readout's full text while it has moved to the Island (8.2 step 4).
    var fallbackText: String?
    /// The same readout without the fields the battery face already shows (V7); nil when not
    /// known (the full text is used).
    var fallbackWithoutBattery: String?
    /// The role of a notice's action (`.primary` is drawn filled, V3), from the notice center.
    @ObservationIgnored var noticeActionRole: (@MainActor (_ activityID: String, _ actionID: String) -> Notice.Action.Role?)?
    /// The battery, kept live from read-only metrics and the system's power state.
    var battery = IslandBatteryState()
    var quickActions: [IslandQuickAction] = []
    var rendering: HUDRendering = .standard
    /// Runs after any action in the expanded Island: the controller collapses it (B9), and ends
    /// the notice whose action it was (its id; nil for anything else).
    @ObservationIgnored var onActionRun: (@MainActor (_ notice: String?) -> Void)?

    /// The face the closed Island shows beside the notch: `wingFace`, its text cut short for a wing.
    var collapsedFace: IslandFace? { wingFace?.compactForWings() }

    /// True when the collapsed face is an idle one (the menu bar readout or a pinned metric), which
    /// never takes the strip under the notch and hides with the menu bar (round 2 A4).
    var collapsedFaceIsIdle: Bool {
        guard let primary = presentation.primary else { return wingFace != nil }
        return primary.rank.isNotice && primary.rank.badgeOnly && fallbackText != nil
    }

    /// The idle readout (menu bar readout text, else the pinned metric), shown as a line in the
    /// expanded Island so it is reachable when the wings had no room for it.
    var idleReadout: String? { fallbackText ?? pinnedMetric?.text }

    /// The readout line the expanded Island draws (V7): never inside a notice; under the battery
    /// face without the fields that face already shows (none left: no line); figure-space padding
    /// (a menu bar alignment aid) removed.
    var expandedReadout: String? {
        if let primary = presentation.primary, primary.rank.isNotice || primary.activity.kind == .notice { return nil }
        var text = idleReadout
        if fallbackText != nil, expandedFace?.battery != nil, let without = fallbackWithoutBattery { text = without }
        guard let cleaned = text?.replacingOccurrences(of: "\u{2007}", with: "").trimmingCharacters(in: .whitespaces),
              !cleaned.isEmpty else { return nil }
        return cleaned
    }

    /// The wing pieces of the collapsed face and their widths (V1): what the controller plans the
    /// wings from and what the wings view frames each piece at.
    var wingContent: IslandWingContent? {
        collapsedFace.map { IslandText.wingContent($0, badges: privacyBadges.count) }
    }

    /// The expanded Island's rows (V4): the controller sizes the shape from it, the view lays out
    /// from it.
    func expandedLayout(topInset: CGFloat, shapeWidth: CGFloat, ear: CGFloat) -> IslandExpandedLayout {
        IslandText.expandedLayout(face: expandedFace, readout: expandedReadout != nil, trayRows: trayRows.count,
                                  actions: !actions.isEmpty, topInset: topInset, shapeWidth: shapeWidth, ear: ear)
    }

    /// The keep-awake activity's id (`KeepAwakeController.activityID`): while it is posted, keep
    /// awake is on.
    nonisolated static let keepAwakeID = "control.keepAwake"

    /// The live music waveform's meter (`IslandController` owns it). Only the waveform view reads
    /// its levels; nothing else observes it through this model.
    @ObservationIgnored var meter: AudioLevelMeter?
    /// The music face's track details from an optional player adapter (`IslandController` owns
    /// them; nil: the generic face). Observable itself: the cover and the bars read it.
    @ObservationIgnored var nowPlaying: IslandNowPlayingDetails?

    /// The face of the primary, or of the idle readout (fallback text, pinned metric); nil while
    /// nothing is happening. Full length (the wings use `collapsedFace`).
    private var wingFace: IslandFace? {
        // A notice that is only a badge (after its peek) never hides the readout that moved to the
        // Island: the readout reads in the wings like any ongoing item. Keep awake still shows.
        if let primary = presentation.primary, !(primary.rank.isNotice && primary.rank.badgeOnly && fallbackText != nil) {
            if Self.isBatteryActivity(primary.id), battery.percent != nil {
                return Self.batteryWingFace(battery, primary: primary.activity)
            }
            return IslandFace(primary.activity)
        }
        if let text = fallbackText {
            return IslandFace(symbol: "gauge.with.dots.needle.50percent", tone: .plain, value: .text(text),
                              title: text)
        }
        if let metric = pinnedMetric {
            return IslandFace(symbol: "pin.fill", tone: metric.state == .normal ? .plain : .caution,
                              value: .text(metric.text), title: metric.text)
        }
        return nil
    }

    /// The face the bezel-expanded bar shows: the primary (full length) or the idle readout, else
    /// the battery, else today's date (a click on the bare notch).
    var bezelFace: IslandFace {
        if let face = wingFace ?? expandedFace { return face }
        return IslandFace(symbol: "calendar", tone: .plain, value: .none,
                          title: Date().formatted(.dateTime.weekday(.wide).day().month(.wide)))
    }

    /// What the bezel-expanded bar says, per kind of activity (`IslandBezelLine`).
    var bezelLine: IslandBezelLine {
        let face = bezelFace
        let primary = wingFace == nil ? nil : presentation.primary?.activity
        let app = face.privacyActivityID.flatMap { IslandAppPresence.identity(forActivityID: $0)?.name }
        return IslandBezelLine.make(face: face, activity: primary, appName: app)
    }

    /// A notice's primary action, drawn at the right end of the bezel bar (its own role first).
    var bezelAction: IslandQuickAction? {
        guard bezelLine.style == .notice else { return nil }
        let own = actions
        return own.first(where: \.prominent) ?? own.first
    }

    /// The face of the expanded Island: the primary, or the battery while idle.
    var expandedFace: IslandFace? {
        if let primary = presentation.primary {
            if Self.isBatteryActivity(primary.id), battery.percent != nil {
                return .battery(battery, title: "Battery", compact: false)
            }
            var face = IslandFace(primary.activity)
            if face.waveform {
                face.subtitle = Self.waveformStatus(face.appBundleID == nil ? nil : meter?.state,
                                                    awaiting: meter?.isAwaitingPermission ?? false,
                                                    enabled: meter?.liveWaveformEnabled ?? false)
            }
            return face
        }
        return battery.percent == nil ? nil : .battery(battery, title: "Battery", compact: false)
    }

    /// The closed Island's battery face. The plug transient states its own direction (the battery
    /// metrics may land a moment after it): connect plays the charge sweep in the state color and
    /// shows the percentage; disconnect fades the bolt, turns the battery white and adds the time
    /// left, only when macOS has an estimate (never a stale time to full, never "Estimating").
    static func batteryWingFace(_ battery: IslandBatteryState, primary: Activity) -> IslandFace {
        if primary.id == "power.charging" {
            // The activity is the settled statement (held while a plug change settles): green
            // with the bolt until it ends, even if the raw charging flag has already moved.
            var state = battery
            state.onAC = true
            state.charging = true
            return .battery(state, title: primary.title, compact: true)
        }
        guard primary.id == "power.plug" else { return .battery(battery, title: primary.title, compact: true) }
        var state = battery
        let connect = IslandPowerSource.isConnect(primary)
        state.onAC = connect
        if !connect { state.charging = false }
        var face = IslandFace.battery(state, title: primary.title, entrance: connect ? .charge : .unplug, compact: true)
        if !connect, !state.timeEstimating, let seconds = state.timeRemaining, seconds.isFinite, seconds > 0 {
            face.detail = HUDFormat.durationText(seconds: seconds) + " left"
        }
        return face
    }

    /// The expanded face's line about the waveform (music): live, or what the ambient animation
    /// stands for, so it never passes for live.
    static func waveformStatus(_ state: AudioLevelMeter.State?, awaiting: Bool, enabled: Bool) -> String {
        guard enabled else { return "Animated, not live" }
        switch state ?? .off {
        case .live: return "Live waveform"
        case .needsPermission: return awaiting ? "Waiting for permission…" : "Animated · Allow live waveform"
        case .denied: return "Animated · Turn on in System Settings"
        case .unavailable(.noSignal): return "Animated · No sound detected yet"
        case .off, .unavailable: return "Animated, not live"
        }
    }

    /// Power activities draw the battery: plug and unplug, charging, Low Power Mode, critical.
    static func isBatteryActivity(_ id: String) -> Bool {
        ["power.plug", "power.charging", "power.lowPower", "power.critical"].contains(id)
    }

    /// Privacy badges (6.4 rule 4): the mic or camera while in use and not the primary.
    var privacyBadges: [IslandEntry] {
        Array(presentation.badges.filter(\.rank.isPrivacy).prefix(IslandConstants.maxBadges))
    }

    /// The expanded actions: the primary's own, else the quick actions; three at most. Never the
    /// quick actions under a notice (C12): a notice without actions gets its own Dismiss from the
    /// notice center. Every action collapses the Island after it runs (B9).
    /// The keep-awake button is left out while keep awake shows as the primary or a tray row,
    /// which carry their own Stop (V5).
    var actions: [IslandQuickAction] {
        let primary = presentation.primary
        let own = primary.map { entry in entry.activity.actions.map { wrap($0, of: entry) } } ?? []
        if !own.isEmpty { return Array(own.prefix(IslandConstants.maxActions)) }
        if let primary, primary.rank.isNotice || primary.activity.kind == .notice { return [] }
        var meterActions: [IslandQuickAction] = []
        if let primary, primary.activity.kind == .nowPlaying, IslandMediaSource.bundleID(fromActivityID: primary.id) != nil,
           let meter {
            meterActions = Self.waveformActions(meter)
        }
        // Music: the player's own transport buttons (only those it supports). They leave the
        // Island open (a deliberate exception to B9: skipping several tracks, or seeing play/pause
        // flip, needs it open). A waveform permission button keeps its place beside play/pause.
        if let primary, primary.activity.kind == .nowPlaying, let nowPlaying,
           let key = IslandMediaSource.mediaKey(fromActivityID: primary.id) {
            let transport = Self.transportActions(nowPlaying, key: key)
            if !transport.isEmpty {
                let offered = meterActions.isEmpty ? transport
                    : meterActions + transport.filter { $0.id == Self.playPauseActionID }
                return Array(offered.prefix(IslandConstants.maxActions))
            }
        }
        let keepAwakeShown = primary?.id == Self.keepAwakeID || presentation.trayRows.contains { $0.id == Self.keepAwakeID }
        let offered = meterActions + quickActions.filter { !(keepAwakeShown && $0.id == Self.keepAwakeID) }
        return Array(offered.prefix(IslandConstants.maxActions)).map { action in
            IslandQuickAction(id: action.id, title: action.title, symbol: action.symbol, prominent: action.prominent,
                              isOn: action.isOn) { [weak self] in
                action.run()
                self?.onActionRun?(nil)
            }
        }
    }

    static let playPauseActionID = "island.music.playPause"
    static let transportPrefix = "island.music."

    /// The actions are the music transport alone (the card then draws its own controls row).
    static func isTransportOnly(_ actions: [IslandQuickAction]) -> Bool {
        !actions.isEmpty && actions.allSatisfy { $0.id.hasPrefix(transportPrefix) }
    }

    /// The music face's transport buttons for the face of `key`: previous, play or pause, next,
    /// each only when the player supports it now (`IslandNowPlayingDetails.controls(for:)`).
    static func transportActions(_ nowPlaying: IslandNowPlayingDetails, key: String) -> [IslandQuickAction] {
        let playing = nowPlaying.isPlaying(key) ?? false
        return nowPlaying.controls(for: key).map { control -> IslandQuickAction in
            switch control {
            case .previous:
                IslandQuickAction(id: "island.music.previous", title: "Previous track", symbol: "backward.fill") {
                    nowPlaying.perform(.previous, for: key)
                }
            case .playPause:
                IslandQuickAction(id: playPauseActionID, title: playing ? "Pause" : "Play",
                                  symbol: playing ? "pause.fill" : "play.fill") {
                    nowPlaying.perform(.playPause, for: key)
                }
            case .next:
                IslandQuickAction(id: "island.music.next", title: "Next track", symbol: "forward.fill") {
                    nowPlaying.perform(.next, for: key)
                }
            }
        }
    }

    /// The waveform's own buttons under the music face: "Allow Live Waveform…" before the first ask
    /// (the system prompt follows), "Open System Settings" and "Try Again" after a denial; none otherwise.
    /// "Allow Live Waveform…" ends in an ellipsis because macOS's permission prompt follows; the
    /// other two only open System Settings or ask again, so they have none.
    static let allowWaveformTitle = "Allow Live Waveform…"
    static let openSettingsTitle = "Open System Settings"
    static let tryAgainTitle = "Try Again"

    static func waveformActions(_ meter: AudioLevelMeter) -> [IslandQuickAction] {
        switch meter.state {
        case .needsPermission where !meter.isAwaitingPermission:
            return [IslandQuickAction(id: "island.waveform.allow", title: Self.allowWaveformTitle, symbol: "waveform") {
                meter.requestPermission()
            }]
        case .denied:
            return [
                IslandQuickAction(id: "island.waveform.settings", title: Self.openSettingsTitle, symbol: nil) {
                    NSWorkspace.shared.open(AudioLevelMeter.privacySettingsURL)
                },
                IslandQuickAction(id: "island.waveform.retry", title: Self.tryAgainTitle, symbol: nil) { meter.requestPermission() },
            ]
        default:
            return []
        }
    }

    /// Other running activities under the primary, at most three, each with up to two of its
    /// actions (B8).
    var trayRows: [IslandTrayRow] {
        presentation.trayRows.prefix(IslandConstants.maxTrayRows).map { entry in
            IslandTrayRow(id: entry.id, face: IslandFace(entry.activity),
                          actions: Array(entry.activity.actions.prefix(2)).map { wrap($0, of: entry) })
        }
    }

    /// An activity's action as a button: its own symbol or none (never a stand-in, V3); a
    /// notice's primary action filled.
    private func wrap(_ action: ActivityAction, of entry: IslandEntry) -> IslandQuickAction {
        let notice = entry.rank.isNotice || entry.activity.kind == .notice ? entry.id : nil
        let prominent = notice != nil && noticeActionRole?(entry.id, action.id) == .primary
        return IslandQuickAction(id: action.id, title: action.title, symbol: action.symbol, prominent: prominent) {
            [weak self] in
            action.run()
            self?.onActionRun?(notice)
        }
    }
}

/// One display's Island: its geometry and the mode its shape is in.
@MainActor @Observable final class IslandDisplayModel {
    let content: IslandContentModel
    var screen: IslandScreen
    var geometry: IslandGeometry
    var mode: IslandMode = .closed
    /// The pointer is on the closed Island: its content grows slightly (the click affordance).
    var hovered = false

    init(content: IslandContentModel, screen: IslandScreen) {
        self.content = content
        self.screen = screen
        geometry = IslandGeometry(screen: screen)
    }

    var visualState: IslandVisualState { IslandVisualState(mode) }
}
