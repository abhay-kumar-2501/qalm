import CoreGraphics
import Foundation
import QalmCore

/// `island.levels.placement`: where the exact levels show when a volume or brightness key is pressed.
enum LevelsPlacement: String, Codable, Sendable, CaseIterable {
    /// A small pill right under the system's own pop-up.
    case nextToHUD
    /// The Island's own readout (its Brightness and Volume switches).
    case island

    var title: String {
        switch self {
        case .nextToHUD: "Next to the system pop-up"
        case .island: "Island"
        }
    }
}

extension SettingKey where Value == Bool {
    /// "Show exact levels with volume/brightness keys", on by default.
    static var levelsCompanionEnabled: SettingKey<Bool> { SettingKey("island.levels.enabled", default: true) }
}

extension SettingKey where Value == LevelsPlacement {
    static var levelsPlacement: SettingKey<LevelsPlacement> { SettingKey("island.levels.placement", default: .nextToHUD) }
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
        /// The on-screen window list (read-only).
        var windows: @MainActor () -> [HUDLocator.Window]
        /// The menu bar display's frame in CoreGraphics coordinates, nil without a display.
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

    private let hub: any SensorHubProviding
    private let settings: any SettingsStoring
    private let deps: Dependencies
    private var settingsTokens: [ObservationToken] = []
    private var subscription: ObservationToken?
    private var hideToken: ObservationToken?
    private var relocateToken: ObservationToken?
    private var last: [MetricID: MetricReading] = [:]
    private var shown: LevelsReadout?

    /// Entrances so far (rapid repeats update in place and do not count).
    private(set) var entrances = 0
    var isShowing: Bool { shown != nil }
    var isSubscribed: Bool { subscription != nil }
    /// One-shots held: zero while idle.
    var pendingOneShots: Int { (hideToken == nil ? 0 : 1) + (relocateToken == nil ? 0 : 1) }

    init(hub: any SensorHubProviding, settings: any SettingsStoring, dependencies: Dependencies) {
        self.hub = hub
        self.settings = settings
        deps = dependencies
    }

    func start() {
        guard settingsTokens.isEmpty else { return }
        settingsTokens = [
            settings.observe(.levelsCompanionEnabled) { [weak self] _ in self?.update() },
            settings.observe(.levelsPlacement) { [weak self] _ in self?.update() },
        ]
        update()
    }

    func stop() {
        settingsTokens.removeAll()
        unsubscribe()
    }

    private var wanted: Bool {
        settings.get(.levelsCompanionEnabled) && settings.get(.levelsPlacement) == .nextToHUD
    }

    private func update() {
        if wanted, subscription == nil {
            let ids = Self.volumeIDs.union([Self.brightness])
            for id in ids { last[id] = hub.latest(id) }
            subscription = hub.subscribe(ids, demand: .event) { [weak self] in self?.receive($0) }
        } else if !wanted {
            unsubscribe()
        }
    }

    private func unsubscribe() {
        subscription = nil
        last.removeAll()
        dismiss()
    }

    /// A batch of change events. The first value of a metric is the current state, never a change.
    private func receive(_ readings: [MetricReading]) {
        var changed: Set<MetricID> = []
        for reading in readings {
            if let old = last[reading.id], old.value != reading.value { changed.insert(reading.id) }
            last[reading.id] = reading
        }
        if changed.contains(Self.brightness) {
            present(brightnessReadout())
        } else if !changed.isDisjoint(with: Self.volumeIDs) {
            present(volumeReadout())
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

    private func present(_ readout: LevelsReadout?) {
        guard let readout, let screen = deps.screen() else { return }
        let hud = HUDLocator.hud(in: deps.windows())
        let entrance = shown == nil
        if entrance { entrances += 1 }
        shown = readout
        deps.presenter.show(readout, frame: HUDLocator.pillFrame(hud: hud ?? HUDLocator.usualHUD(screen: screen), screen: screen),
                            entrance: entrance)
        hideToken = deps.scheduler.schedule(after: Self.lifetime) { [weak self] in self?.dismiss() }
        relocateToken = nil
        if hud == nil {
            // The pop-up may still be animating in: look once more, shortly, then stop looking.
            relocateToken = deps.scheduler.schedule(after: Self.relocateDelay) { [weak self] in self?.relocate() }
        }
    }

    private func relocate() {
        relocateToken = nil
        guard let shown, let screen = deps.screen(), let hud = HUDLocator.hud(in: deps.windows()) else { return }
        deps.presenter.show(shown, frame: HUDLocator.pillFrame(hud: hud, screen: screen), entrance: false)
    }

    private func dismiss() {
        hideToken = nil
        relocateToken = nil
        guard shown != nil else { return }
        shown = nil
        deps.presenter.hide()
    }
}
