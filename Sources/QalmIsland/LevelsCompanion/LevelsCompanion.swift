import CoreGraphics
import Foundation
import QalmCore

/// `island.levels.placement`: where the exact levels show when a volume or brightness key is
/// pressed. The Island's own wing readouts always show, whatever this says; `nextToHUD` only adds
/// the optional pill under the system pop-up (off by default; the Island-only build has none).
/// The default is the Island (no separate widget). A "next to the pop-up" choice stored before the
/// Island showed levels itself is moved to the Island once (`migrateStoredPlacement`).
enum LevelsPlacement: String, Codable, Sendable, CaseIterable {
    /// A small pill right under the system's own pop-up (an option, off by default).
    case nextToHUD
    /// The Island's own readouts; no pill (the default).
    case island
    /// Neither.
    case off

    var title: String {
        switch self {
        case .nextToHUD: "Next to the system pop-up"
        case .island: "In the Island"
        case .off: "Off"
        }
    }
}

extension SettingKey where Value == LevelsPlacement {
    static var levelsPlacement: SettingKey<LevelsPlacement> { SettingKey("island.levels.placement", default: .island) }
}

extension SettingKey where Value == Bool {
    /// Set once `LevelsPlacement.migrateStoredPlacement` has run.
    static var levelsPlacementMigrated: SettingKey<Bool> { SettingKey("island.levels.placementMigrated", default: false) }
}

extension LevelsPlacement {
    /// One-time: a stored "next to the pop-up" (chosen when it was the only place for exact levels)
    /// becomes "In the Island", so the old pill never shows unasked and those users get the
    /// Island's levels. A pill chosen again afterwards is an explicit option and is kept.
    /// Returns true when it changed the stored value.
    @MainActor @discardableResult
    static func migrateStoredPlacement(in settings: any SettingsStoring) -> Bool {
        guard !settings.get(.levelsPlacementMigrated) else { return false }
        settings.set(.levelsPlacementMigrated, true)
        guard settings.get(.levelsPlacement) == .nextToHUD else { return false }
        settings.set(.levelsPlacement, .island)
        return true
    }
}

/// Draws the pill. Frames are in CoreGraphics coordinates (origin top-left of the main display).
@MainActor protocol LevelsPresenting: AnyObject {
    /// `entrance` is true only when the pill was not on screen; otherwise it updates in place.
    func show(_ readout: LevelsReadout, frame: CGRect, entrance: Bool)
    func hide()
}

/// The exact levels beside the macOS volume and brightness pop-up (section F). qalm cannot draw
/// inside Apple's pop-up and never intercepts the keys or changes a setting: this companion
/// listens to the change events the hub already has (CoreAudio volume, mute and output device
/// listeners; the built-in display's brightness watch, which ignores slow auto-brightness), and
/// shows a non-interactive pill under the pop-up for as long as it stays (1.5 s after the last
/// change). Idle cost: one event subscription, no timer. While a change is on screen it holds the
/// hide one-shot and, if the pop-up was not found yet, one 0.15 s re-locate; both end with it.
@MainActor final class LevelsCompanion {
    struct Dependencies {
        var scheduler: any OneShotScheduling
        /// Seconds, monotonic (the settle windows).
        var clock: @MainActor () -> TimeInterval
        /// The on-screen window list (read-only).
        var windows: @MainActor () -> [HUDLocator.Window]
        /// The display with the active menu bar, in CoreGraphics coordinates; nil without one.
        var screen: @MainActor () -> CGRect?
        var presenter: any LevelsPresenting
    }

    static let volume: MetricID = "audio.output.volume"
    static let volumeDB: MetricID = "audio.output.volumeDB"
    static let muted: MetricID = "audio.output.muted"
    static let device: MetricID = "audio.output.device"
    static let brightness: MetricID = "display.brightnessEvents"
    static let volumeIDs: Set<MetricID> = [volume, volumeDB, muted, device]
    static let lifetime: Double = 1.5
    static let relocateDelay: Double = 0.15
    /// After an output-device change (AirPods connecting send several), level changes only
    /// update a pill already on screen, never start one.
    static let deviceSettle: Double = 2

    private let hub: any SensorHubProviding
    private let settings: any SettingsStoring
    private let deps: Dependencies
    private var settingsToken: ObservationToken?
    private var subscription: ObservationToken?
    private var catalogToken: ObservationToken?
    private var hideToken: ObservationToken?
    private var relocateToken: ObservationToken?
    private var pendingToken: ObservationToken?
    private var last: [MetricID: MetricReading] = [:]
    private var shown: LevelsReadout?
    /// The pop-up's frame while the pill shows (no window list copy per event of a held key).
    private var hudFrame: CGRect?
    private var deviceChangedAt: TimeInterval = -.infinity

    /// Entrances so far (rapid repeats update in place and do not count).
    private(set) var entrances = 0
    /// Window-list reads so far.
    private(set) var windowReads = 0
    var isShowing: Bool { shown != nil }
    var isSubscribed: Bool { subscription != nil }
    /// One-shots held: zero while idle.
    var pendingOneShots: Int {
        [hideToken, relocateToken, pendingToken].filter { $0 != nil }.count
    }

    init(hub: any SensorHubProviding, settings: any SettingsStoring, dependencies: Dependencies) {
        self.hub = hub
        self.settings = settings
        deps = dependencies
    }

    func start() {
        guard settingsToken == nil else { return }
        settingsToken = settings.observe(.levelsPlacement) { [weak self] _ in self?.update() }
        update()
    }

    func stop() {
        settingsToken = nil
        unsubscribe()
    }

    private func update() {
        let wanted = settings.get(.levelsPlacement) == .nextToHUD
        if wanted, subscription == nil {
            rebaseline()
            subscription = hub.subscribe(Self.volumeIDs.union([Self.brightness]), demand: .event) { [weak self] in
                self?.receive($0)
            }
            // A rediscovery (a display plugged in) re-delivers current values: never a change.
            catalogToken = hub.observeCatalog { [weak self] in
                self?.pendingToken = nil
                self?.rebaseline()
            }
        } else if !wanted {
            unsubscribe()
        }
    }

    private func rebaseline() {
        for id in Self.volumeIDs.union([Self.brightness]) { last[id] = hub.latest(id) }
    }

    private func unsubscribe() {
        subscription = nil
        catalogToken = nil
        pendingToken = nil
        last.removeAll()
        dismiss()
    }

    /// A batch of change events. The first value of a metric is the current state, never a change.
    /// Shown on the next turn, so a rediscovery's re-delivery (followed at once by the catalogue
    /// change) is dropped rather than shown.
    private func receive(_ readings: [MetricReading]) {
        var changed: [MetricID: (old: MetricReading, new: MetricReading)] = [:]
        for reading in readings {
            if let old = last[reading.id], old.value != reading.value { changed[reading.id] = (old, reading) }
            last[reading.id] = reading
        }
        let now = deps.clock()
        let readout: LevelsReadout?
        if changed[Self.brightness] != nil {
            readout = brightnessReadout()
        } else if changed[Self.device] != nil {
            let storm = now - deviceChangedAt < Self.deviceSettle
            deviceChangedAt = now
            readout = storm && shown == nil ? nil : volumeReadout()
        } else if Set(changed.keys).isDisjoint(with: Self.volumeIDs) {
            readout = nil
        } else {
            // Every change of the level or mute is shown, fine ⇧⌥ steps and any device's own
            // curve included (a key-like-step test hid those); only a device-connect storm
            // starts nothing.
            let settling = now - deviceChangedAt < Self.deviceSettle
            readout = shown != nil || !settling ? volumeReadout() : nil
        }
        guard let readout else { return }
        pendingToken = deps.scheduler.schedule(after: 0) { [weak self] in
            self?.pendingToken = nil
            self?.present(readout)
        }
    }

    private func brightnessReadout() -> LevelsReadout? {
        guard let value = last[Self.brightness]?.value, let event = BrightnessEvent.decode(value) else { return nil }
        return LevelsFormat.brightness(nits: event.nits, estimated: event.estimated, percent: event.percent)
    }

    private func volumeReadout() -> LevelsReadout? {
        let deviceDate = last[Self.device]?.date
        /// A level older than the current output device belongs to the previous device.
        func current(_ id: MetricID) -> MetricValue? {
            guard let reading = last[id] else { return nil }
            if let deviceDate, reading.date < deviceDate { return nil }
            return reading.value
        }
        return LevelsFormat.volume(percent: current(Self.volume)?.number, decibels: current(Self.volumeDB)?.number,
                                   muted: current(Self.muted)?.flag ?? false, device: last[Self.device]?.value.text)
    }

    private func locate(screen: CGRect) -> CGRect? {
        windowReads += 1
        return HUDLocator.hud(in: deps.windows(), screen: screen)
    }

    private func present(_ readout: LevelsReadout) {
        guard let screen = deps.screen() else { return }
        let entrance = shown == nil
        if entrance {
            entrances += 1
            hudFrame = locate(screen: screen)
        }
        shown = readout
        deps.presenter.show(readout, frame: HUDLocator.pillFrame(glass: hudFrame ?? HUDLocator.usualGlass(screen: screen),
                                                                 screen: screen),
                            entrance: entrance)
        hideToken = deps.scheduler.schedule(after: Self.lifetime) { [weak self] in self?.dismiss() }
        if entrance, hudFrame == nil {
            // The pop-up may still be animating in: look once more, shortly, then stop looking.
            relocateToken = deps.scheduler.schedule(after: Self.relocateDelay) { [weak self] in self?.relocate() }
        }
    }

    private func relocate() {
        relocateToken = nil
        guard let shown, let screen = deps.screen(), let hud = locate(screen: screen) else { return }
        hudFrame = hud
        deps.presenter.show(shown, frame: HUDLocator.pillFrame(glass: hud, screen: screen), entrance: false)
    }

    private func dismiss() {
        hideToken = nil
        relocateToken = nil
        hudFrame = nil
        guard shown != nil else { return }
        shown = nil
        deps.presenter.hide()
    }
}
