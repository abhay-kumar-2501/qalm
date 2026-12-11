import Foundation
import QalmCore

/// The small system activity sources the Island hosts (spec 6.4): power, audio (volume, output,
/// microphone mute), brightness, privacy, Bluetooth, Focus and the app playing audio. Each is installed only while the Island is on and its kind is enabled,
/// reads data only through `context.sensors` and posts through `context.activities`.
///
/// Demand: `.event` for listener-backed leaves (no timer is started), `.passive` for values a
/// source only displays. The current state the hub may deliver right after subscribing is not a
/// change: every change-triggered activity compares with the last known value, seeded from
/// `latest` when installing.
///
/// The hub discovers its probes asynchronously, so a source may be installed before the catalogue
/// exists. Sources therefore subscribe to their metrics whether or not the hub knows them yet (the
/// hub keeps such subscriptions and serves them once discovery lands); `catalogChanged()` re-reads
/// the state once it does.
@MainActor final class IslandSystemSources {
    struct Environment {
        var hub: any SensorHubProviding
        var activities: any ActivityPosting
        var verbs: any VerbRegistering
        /// App name for a bundle ID (the mic's users, the app playing audio).
        var appName: @MainActor (String) -> String
        /// One-shots (the debounce of the app playing audio); without it that source is not installed.
        var scheduler: (any OneShotScheduling)?
        /// qalm's own bundle ID: its own sounds are never "playing".
        var ownBundleID: String? = Bundle.main.bundleIdentifier
        /// Which app is behind an audio process (system signals only). Without it, names come
        /// from `appName` by bundle ID.
        var apps: IslandAppDirectory?
        /// The clock (a call's start).
        var now: @MainActor () -> Date = { Date() }
        /// qalm's own PID: only this process (and qalm's bundle) is left out, not processes it started.
        var ownPID: Int32 = ProcessInfo.processInfo.processIdentifier
        /// The shown player's track details from an optional adapter (Spotify, Music): the media
        /// source tells it which app shows. nil: the generic music face only.
        var nowPlaying: IslandNowPlayingDetails?
    }

    private let env: Environment
    private var sources: [ActivityKind: IslandActivitySource] = [:]
    private(set) var focusActive = false
    /// Called when the Focus state changes (quiet in Focus).
    var onFocusChange: (@MainActor (Bool) -> Void)?

    init(environment: Environment) {
        env = environment
    }

    /// Whether the hub has `system.focus` (open point 5: unverified, shipped only if it works).
    var focusAvailable: Bool { env.hub.descriptor(IslandFocusSource.metric) != nil }

    /// Installs the sources of `kinds` and removes the others. Focus is also installed for quiet in
    /// Focus when `needsFocusState`, without posting its activity unless `.focus` is enabled.
    func update(enabled kinds: Set<ActivityKind>, needsFocusState: Bool) {
        var wanted: [ActivityKind: () -> IslandActivitySource] = [
            .power: { IslandPowerSource(env: self.env) },
            .audio: { IslandAudioSource(env: self.env) },
            .brightness: { IslandBrightnessSource(env: self.env) },
            .privacy: { IslandPrivacySource(env: self.env) },
            .bluetooth: { IslandBluetoothSource(env: self.env) },
        ]
        if env.scheduler != nil { wanted[.nowPlaying] = { IslandMediaSource(env: self.env) } }
        wanted = wanted.filter { kinds.contains($0.key) }
        let focusPosts = kinds.contains(.focus)
        if focusAvailable, focusPosts || needsFocusState {
            wanted[.focus] = {
                let source = IslandFocusSource(env: self.env)
                source.onChange = { [weak self] active in
                    guard let self, self.focusActive != active else { return }
                    self.focusActive = active
                    self.onFocusChange?(active)
                }
                return source
            }
        }
        for (kind, source) in sources where wanted[kind] == nil {
            source.uninstall()
            sources.removeValue(forKey: kind)
            if kind == .focus, focusActive {
                focusActive = false
                onFocusChange?(false)
            }
        }
        (sources[.focus] as? IslandFocusSource)?.postsActivity = focusPosts
        for (kind, make) in wanted where sources[kind] == nil {
            let source = make()
            (source as? IslandFocusSource)?.postsActivity = focusPosts
            sources[kind] = source
            source.install()
        }
    }

    /// The hub's catalogue changed (discovery finished, hardware came or went): every source
    /// re-reads the state it shows. Subscriptions are kept as they are (no duplicates).
    func catalogChanged() {
        for source in sources.values { source.catalogChanged() }
    }

    #if QALM_ISLAND_DEMO
    /// On-device check only (see `IslandController.installDemoHook`).
    func demo(_ command: String) {
        let parts = command.split(separator: " ").map(String.init)
        switch parts.first {
        case "plug": (sources[.power] as? IslandPowerSource)?.demo(external: true)
        case "unplug": (sources[.power] as? IslandPowerSource)?.demo(external: false)
        case "play": (sources[.nowPlaying] as? IslandMediaSource)?.demo(playing: parts.count > 1 ? [parts[1]] : [])
        case "stop": (sources[.nowPlaying] as? IslandMediaSource)?.demo(playing: [])
        default: break
        }
    }
    #endif

    func stop() {
        for source in sources.values { source.uninstall() }
        sources.removeAll()
        focusActive = false
    }

    /// Sensor subscriptions held (Diagnostics: listeners installed).
    var subscriptionCount: Int { sources.values.reduce(0) { $0 + $1.subscriptionCount } }
    var installedKinds: Set<ActivityKind> { Set(sources.keys) }
    /// One-shots the sources hold (the media debounce, only while an app has just started playing).
    var pendingOneShots: Int {
        ((sources[.nowPlaying] as? IslandMediaSource)?.pendingOneShots ?? 0)
            + ((sources[.power] as? IslandPowerSource)?.pendingOneShots ?? 0)
    }
}

/// One source: subscribes, remembers the last values, posts and ends activities.
@MainActor class IslandActivitySource {
    let env: IslandSystemSources.Environment
    private var tokens: [ObservationToken] = []
    /// Ongoing activities this source posted, ended on uninstall.
    private var postedOngoing: Set<String> = []
    /// Last value per metric (seeded from `latest`).
    var last: [MetricID: MetricValue] = [:]

    init(env: IslandSystemSources.Environment) {
        self.env = env
    }

    /// The app resolver (the environment's, else names by bundle ID from `appName`).
    lazy var apps: IslandAppDirectory = env.apps
        ?? IslandAppDirectory(system: IslandNamedAppSystem(appName: env.appName), background: .inline)

    var subscriptionCount: Int { tokens.count }

    /// (event-driven metrics, display-only metrics)
    var metrics: (event: Set<MetricID>, passive: Set<MetricID>) { ([], []) }

    /// Subscribes to every metric of the source, known to the hub or not yet: discovery is
    /// asynchronous, and the hub serves a subscription made before it as soon as the metric
    /// exists (a metric whose probe failed simply never delivers, at no cost).
    func install() {
        let (event, passive) = metrics
        for id in event.union(passive) { if let value = env.hub.latest(id)?.value { last[id] = value } }
        if !event.isEmpty {
            tokens.append(env.hub.subscribe(event, demand: .event) { [weak self] readings in self?.receive(readings) })
        }
        if !passive.isEmpty {
            tokens.append(env.hub.subscribe(passive, demand: .passive) { [weak self] readings in self?.receive(readings) })
        }
        start()
    }

    /// The catalogue changed: values that arrived without a batch for this source (or before it
    /// was installed) seed `last`, then the source re-states what it shows. Never a "change".
    func catalogChanged() {
        let (event, passive) = metrics
        for id in event.union(passive) where last[id] == nil {
            if let value = env.hub.latest(id)?.value { last[id] = value }
        }
        resync()
    }

    /// Re-states the activities that are states (charging, mic in use); idempotent.
    func resync() {}

    func uninstall() {
        willUninstall()
        tokens.removeAll()
        for id in postedOngoing {
            env.activities.end(id: id)
            IslandAppPresence.set(nil, for: id)
        }
        postedOngoing.removeAll()
        last.removeAll()
    }

    /// Called once after subscribing, with `last` seeded: post activities that are states.
    func start() {}

    /// Called first thing on uninstall (a source cancels its one-shots here).
    func willUninstall() {}

    /// A batch arrived. `previous` holds the values before it.
    func handle(_ batch: [MetricID: MetricValue], previous: [MetricID: MetricValue]) {}

    private func receive(_ readings: [MetricReading]) {
        let previous = last
        var batch: [MetricID: MetricValue] = [:]
        for reading in readings {
            batch[reading.id] = reading.value
            last[reading.id] = reading.value
        }
        handle(batch, previous: previous)
    }

    // MARK: Helpers

    func post(_ activity: Activity) {
        if activity.lifetime == .ongoing { postedOngoing.insert(activity.id) }
        // The face draws the app's icon: resolve it off the main thread now, once.
        if let bundleID = IslandMediaSource.bundleID(fromActivityID: activity.id) { IslandAppIcon.prefetch(bundleID) }
        env.activities.post(activity)
    }

    func end(_ id: String) {
        guard postedOngoing.remove(id) != nil else { return }
        env.activities.end(id: id)
        IslandAppPresence.set(nil, for: id)
    }

    func isPosted(_ id: String) -> Bool { postedOngoing.contains(id) }

    /// A value changed in `batch` from a known previous value.
    func changed(_ id: MetricID, _ batch: [MetricID: MetricValue], _ previous: [MetricID: MetricValue]) -> Bool {
        guard let new = batch[id], let old = previous[id] else { return false }
        return new != old
    }

    /// `latest` formatted with its descriptor, or with `unit` when the hub has no descriptor.
    func formatted(_ id: MetricID, unit: MetricUnit, digits: Int = 0) -> String? {
        guard let current = value(id) else { return nil }
        if let descriptor = env.hub.descriptor(id) { return HUDFormat.reading(current, descriptor: descriptor) }
        if case .text(let text) = current { return text }
        return SensorValues.number(current).map { HUDFormat.value($0, unit: unit, fractionDigits: digits) }
    }

    func unit(_ id: MetricID) -> MetricUnit? { env.hub.descriptor(id)?.unit }

    func percent(_ id: MetricID) -> Double? { SensorValues.percent(value(id), unit: unit(id)) }

    /// The freshest value: the hub's latest (a batch for another subscription of this source may
    /// not have arrived yet), else the last one seen.
    func value(_ id: MetricID) -> MetricValue? { env.hub.latest(id)?.value ?? last[id] }

    /// `82 %` style readout (thin space, as every HUD value).
    static func percentText(_ percent: Double) -> String {
        HUDFormat.value(percent.rounded(), unit: .percent)
    }
}

// MARK: - Power

/// `power.plug` (transient 2.5 s, after a 0.3 s debounce), `power.charging` (ongoing) and
/// `power.critical` (urgent 8 s).
///
/// The plug transient announces a settled change only: each change re-arms one 0.3 s one-shot,
/// and when it fires the state then is compared with the last one announced (seeded from the
/// state at install). A fast plug-unplug that ends where it started shows nothing; one that ends
/// elsewhere shows once, for where it ended. The same value delivered again (wake, unlock, a
/// catalogue rebuild) is never a change, so nothing replays.
@MainActor final class IslandPowerSource: IslandActivitySource {
    static let source: MetricID = "power.source"
    static let charging: MetricID = "battery.isCharging"
    static let percent: MetricID = "battery.percent"
    static let watts: MetricID = "power.adapter.watts"
    static let adapterName: MetricID = "power.adapter.name"
    static let contract: MetricID = "power.adapter.contract"
    /// The wing text for a charger whose wattage is unknown (8 characters at most).
    static let adapterWingText = "Adapter"
    static let voltage: MetricID = "battery.voltage"
    static let amperage: MetricID = "battery.amperage"
    static let timeRemaining: MetricID = "battery.timeRemaining"
    static let systemLoad: MetricID = "power.systemLoad"

    override var metrics: (event: Set<MetricID>, passive: Set<MetricID>) {
        ([Self.source, Self.charging],
         [Self.percent, Self.watts, Self.adapterName, Self.contract, Self.voltage, Self.amperage,
          Self.timeRemaining, Self.systemLoad])
    }

    /// The external-power state last announced (or seen at install); nil while unknown.
    private(set) var settledExternal: Bool?
    private var plugToken: ObservationToken?

    /// The plug debounce, while a change waits to settle.
    var pendingOneShots: Int { plugToken == nil ? 0 : 1 }

    /// A connect transient (as opposed to a disconnect one), from the activity this source posts.
    nonisolated static func isConnect(_ activity: Activity) -> Bool { activity.glyph.symbol == "bolt.fill" }

    override func start() {
        settledExternal = knownExternal
        updateCharging()
    }

    override func resync() {
        if settledExternal == nil, plugToken == nil { settledExternal = knownExternal }
        updateCharging()
    }

    override func willUninstall() {
        plugToken = nil
        settledExternal = nil
    }

    override func handle(_ batch: [MetricID: MetricValue], previous: [MetricID: MetricValue]) {
        // The plug transient follows `power.source`; without that leaf, `battery.isCharging`
        // (which also flips at full charge, so it is only the fallback).
        let usesSource = env.hub.descriptor(Self.source) != nil || previous[Self.source] != nil || batch[Self.source] != nil
        let plugChanged = usesSource ? changed(Self.source, batch, previous) : changed(Self.charging, batch, previous)
        if plugChanged {
            if settledExternal == nil {
                // Known only from this batch's previous value: the state before the change.
                settledExternal = usesSource ? SensorValues.isExternalPower(previous[Self.source])
                    : SensorValues.flag(previous[Self.charging])
            }
            armPlug()
        } else if settledExternal == nil, plugToken == nil {
            settledExternal = knownExternal
        }
        checkCritical(batch, previous)
        checkFull(batch, previous)
        updateCharging()
    }

    /// The battery reached 100 % on the charger (a crossing, never the state at install or a repeat).
    private func checkFull(_ batch: [MetricID: MetricValue], _ previous: [MetricID: MetricValue]) {
        guard batch[Self.percent] != nil, onExternalPower,
              let old = SensorValues.percent(previous[Self.percent], unit: unit(Self.percent)),
              let new = percent(Self.percent), old < 100, new >= 100 else { return }
        post(Activity(id: "power.full", kind: .power, lifetime: .transient(seconds: IslandConstants.fullSeconds),
                      glyph: ActivityGlyph(symbol: "battery.100percent", tint: .accent),
                      readout: .text(Self.percentText(new)), title: "Fully charged"))
    }

    private var onExternalPower: Bool {
        #if QALM_ISLAND_DEMO
        if let demoExternal { return demoExternal }
        #endif
        return SensorValues.isExternalPower(value(Self.source)) ?? (SensorValues.flag(value(Self.charging)) ?? false)
    }

    #if QALM_ISLAND_DEMO
    private var demoExternal: Bool?
    func demo(external: Bool) {
        demoExternal = external
        armPlug()
    }
    #endif

    /// External power as known now, nil before any reading.
    private var knownExternal: Bool? {
        SensorValues.isExternalPower(value(Self.source)) ?? SensorValues.flag(value(Self.charging))
    }

    /// Re-arms the debounce (trailing: the last change starts the wait). Without a scheduler the
    /// change is announced at once.
    private func armPlug() {
        guard let scheduler = env.scheduler else {
            plugSettled()
            return
        }
        plugToken = scheduler.schedule(after: IslandConstants.plugDebounce) { [weak self] in self?.plugSettled() }
    }

    private func plugSettled() {
        plugToken = nil
        let now = onExternalPower
        if now != settledExternal {                     // back where it was: nothing to announce
            settledExternal = now
            postPlug()
        }
        updateCharging()                                 // after the transient, so it sits under it
    }

    private func postPlug() {
        let external = onExternalPower
        let wattsText = SensorValues.number(value(Self.watts)).map { HUDFormat.value($0.rounded(), unit: .watts) }
        var rows: [(label: String, value: String)] = []
        if external {
            if let name = SensorValues.text(value(Self.adapterName)) { rows.append(("Adapter", name)) }
            if let wattsText { rows.append(("Rated", wattsText)) }
            if let contract = SensorValues.text(value(Self.contract)) { rows.append(("Supplies", contract)) }
            if SensorValues.flag(value(Self.charging)) == true, let full = timeRemainingText() { rows.append(("Full in", full)) }
        } else if let left = timeRemainingText() {
            rows.append(("Time left", left))
        }
        post(Activity(id: "power.plug", kind: .power, lifetime: .transient(seconds: external ? IslandConstants.plugSeconds : IslandConstants.unplugSeconds),
                      glyph: ActivityGlyph(symbol: external ? "bolt.fill" : "battery.75percent",
                                           tint: external ? .accent : .muted),
                      readout: .text(external ? (wattsText ?? Self.adapterWingText) : "Battery"),
                      title: external ? "Charger connected" : "On battery",
                      subtitle: external ? SensorValues.text(value(Self.adapterName)) : nil,
                      rows: rows))
    }

    /// "26 min", "1 h 5 min"; "Estimating…" while macOS estimates or the value is from before the
    /// last charging change; nil without the leaf.
    private func timeRemainingText() -> String? {
        let reading = env.hub.latest(Self.timeRemaining)
            ?? last[Self.timeRemaining].map { MetricReading(id: Self.timeRemaining, value: $0, date: .distantFuture) }
        switch SensorValues.timeRemaining(reading, chargingReading: env.hub.latest(Self.charging)) {
        case .known(let seconds): return HUDFormat.durationText(seconds: seconds)
        case .estimating: return HUDFormat.estimatingText
        case .unknown: return nil
        }
    }

    private var lastChargingSignature: String?

    private func updateCharging() {
        // While a plug change settles, charging stays as it was: the Island neither shows the
        // charging wings a moment before the connect transient nor drops them before the
        // disconnect one (no flicker); the change lands when the debounce fires.
        guard plugToken == nil else { return }
        let charging = SensorValues.flag(value(Self.charging)) ?? false
        guard charging, let percent = percent(Self.percent), percent < 100 else {
            lastChargingSignature = nil
            end("power.charging")
            return
        }
        var rows: [(label: String, value: String)] = []
        if let watts = SensorValues.number(value(Self.watts)) {
            rows.append(("Adapter", HUDFormat.value(watts.rounded(), unit: .watts)))
        }
        let electrical = [formatted(Self.voltage, unit: .volts, digits: 1), formatted(Self.amperage, unit: .milliamperes)]
            .compactMap { $0 }
        if !electrical.isEmpty { rows.append(("Battery", electrical.joined(separator: " · "))) }
        if let full = timeRemainingText() { rows.append(("Full in", full)) }
        let readout = Self.percentText(percent)
        let signature = ([readout] + rows.map { "\($0.label)=\($0.value)" }).joined(separator: "|")
        guard signature != lastChargingSignature || !isPosted("power.charging") else { return }
        lastChargingSignature = signature
        post(Activity(id: "power.charging", kind: .power, lifetime: .ongoing,
                      glyph: ActivityGlyph(symbol: "bolt.fill", tint: .accent, progress: percent / 100),
                      readout: .text(readout), title: "Charging",
                      subtitle: SensorValues.text(value(Self.adapterName)), rows: rows))
    }

    private func checkCritical(_ batch: [MetricID: MetricValue], _ previous: [MetricID: MetricValue]) {
        guard batch[Self.percent] != nil, !onExternalPower,
              let old = SensorValues.percent(previous[Self.percent], unit: unit(Self.percent)),
              let new = percent(Self.percent) else { return }
        guard IslandConstants.criticalThresholds.contains(where: { old > $0 && new <= $0 }) else { return }
        var rows: [(label: String, value: String)] = []
        if let left = timeRemainingText() { rows.append(("Time left", left)) }
        if let draw = formatted(Self.systemLoad, unit: .watts, digits: 1) { rows.append(("Power draw", draw)) }
        post(Activity(id: "power.critical", kind: .power, lifetime: .transient(seconds: IslandConstants.criticalSeconds),
                      urgency: .urgent, glyph: ActivityGlyph(symbol: "battery.0percent", tint: .warning),
                      readout: .text(Self.percentText(new)), title: "Battery low",
                      subtitle: "Connect the charger soon.", rows: rows))
    }
}

// MARK: - Audio

/// Readouts in the style of the system's own (which still shows; nothing is intercepted and
/// nothing is written): `audio.volume` (speaker, level bar, "62%" or "Muted"; updated in place
/// while the keys are held and gone 1.5 s after the last change), `audio.route` (the new output
/// device, 3 s) and `audio.micMute` (the input muted or unmuted, 1.5 s).
@MainActor final class IslandAudioSource: IslandActivitySource {
    static let volume: MetricID = "audio.output.volume"
    static let muted: MetricID = "audio.output.muted"
    static let device: MetricID = "audio.output.device"
    static let transport: MetricID = "audio.output.transport"
    static let volumeDB: MetricID = "audio.output.volumeDB"
    static let sampleRate: MetricID = "audio.output.sampleRate"
    static let bitDepth: MetricID = "audio.output.bitDepth"
    static let inputMuted: MetricID = "audio.input.muted"

    override var metrics: (event: Set<MetricID>, passive: Set<MetricID>) {
        ([Self.volume, Self.muted, Self.device, Self.transport, Self.inputMuted],
         [Self.volumeDB, Self.sampleRate, Self.bitDepth])
    }

    /// The current output reports a volume. False after a device change that brought none (HDMI,
    /// some AirPlay): the level the hub still holds belongs to the previous device.
    private var deviceHasVolume = true
    private lazy var marks = IslandLevelMarks(scheduler: env.scheduler)

    override func start() {
        deviceHasVolume = last[Self.volume] != nil
        marks.seed(percent(Self.volume).map { $0 / 100 })
    }

    override func willUninstall() { marks.cancel() }

    override func handle(_ batch: [MetricID: MetricValue], previous: [MetricID: MetricValue]) {
        if changed(Self.inputMuted, batch, previous) { postMicMute() }
        let deviceChanged = changed(Self.device, batch, previous)
        if batch[Self.volume] != nil {
            deviceHasVolume = true
        } else if deviceChanged {
            deviceHasVolume = false
        }
        if deviceChanged {
            // A new device brings its own volume in the same batch: that is not a volume change.
            marks.seed(deviceHasVolume ? percent(Self.volume).map { $0 / 100 } : nil)
            postRoute()
        } else if changed(Self.volume, batch, previous) || changed(Self.muted, batch, previous) {
            // The sources are installed before the state arrives: the value before this press is
            // the first press's direction.
            marks.seedIfEmpty(SensorValues.percent(previous[Self.volume], unit: unit(Self.volume)).map { $0 / 100 })
            postVolume()
        }
    }

    private func formatText() -> String? {
        let parts = [formatted(Self.sampleRate, unit: .kilohertz, digits: 1), formatted(Self.bitDepth, unit: .bits)]
            .compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func volumeSymbol(level: Double, muted: Bool) -> String {
        IslandLevels.volumeSymbol(level: level, muted: muted)
    }

    private func postVolume() {
        let muted = SensorValues.flag(value(Self.muted)) ?? false
        let reported = deviceHasVolume ? percent(Self.volume).map { $0 / 100 } : nil
        // An output with no volume control never shows a number: it says so (muted still shows).
        let raw: Double
        if let reported { raw = reported } else if muted { raw = 0 } else { return postNoVolume() }
        let level = muted ? 0 : raw
        var rows: [(label: String, value: String)] = []
        if let device = SensorValues.text(value(Self.device)) {
            // Not the built-in speakers: an "Output" row, which the wing shows after the level.
            let builtIn = Self.isBuiltIn(transport: SensorValues.text(value(Self.transport)))
            rows.append((builtIn ? "Device" : IslandFace.outputRowLabel, device))
        }
        if let db = formatted(Self.volumeDB, unit: .decibels, digits: 1) { rows.append(("Level", db)) }
        if let format = formatText() { rows.append(("Format", format)) }
        let mark = reported == nil ? nil : marks.press(to: raw) { [weak self] resting in self?.settleVolume(resting) }
        let activity = IslandLevels.marked(
            Activity(id: "audio.volume", kind: .audio, lifetime: .transient(seconds: IslandConstants.volumeSeconds),
                     glyph: ActivityGlyph(symbol: Self.volumeSymbol(level: level, muted: muted), tint: .primary),
                     readout: .level(level), title: "Volume",
                     subtitle: muted ? "Muted" : IslandFace.percent(level), rows: rows), muted ? nil : mark)
        shownVolume = activity
        post(activity)
    }

    /// The last volume readout, re-posted without its direction when that fades.
    private var shownVolume: Activity?

    private func settleVolume(_ resting: IslandLevelMark?) {
        guard let shown = shownVolume else { return }
        let muted = SensorValues.flag(value(Self.muted)) ?? false
        let seconds = IslandConstants.volumeSeconds - IslandLevels.markSeconds
        post(IslandLevels.marked(shown, muted ? nil : resting, seconds: seconds))
    }

    private func postNoVolume() {
        marks.cancel()
        shownVolume = nil
        let transport = SensorValues.text(value(Self.transport))
        post(noVolumeActivity(id: "audio.volume", transport: transport, seconds: IslandConstants.volumeSeconds))
    }

    private func noVolumeActivity(id: String, transport: String?, seconds: Double) -> Activity {
        let name = SensorValues.text(value(Self.device)) ?? "Output"
        return Activity(id: id, kind: .audio, lifetime: .transient(seconds: seconds),
                        glyph: ActivityGlyph(symbol: Self.routeSymbol(transport: transport), tint: .primary),
                        readout: .text(IslandLevels.noVolumeText), title: name, subtitle: IslandLevels.noVolumeMessage)
    }

    /// The output is the Mac's own (or its connection is unknown: never named in the wing then).
    static func isBuiltIn(transport: String?) -> Bool {
        guard let transport, !transport.isEmpty else { return true }
        return transport.lowercased().contains("built")
    }

    static func routeSymbol(transport: String?) -> String {
        let t = transport?.lowercased() ?? ""
        if t.contains("bluetooth") { return "headphones" }
        if t.contains("hdmi") || t.contains("displayport") || t.contains("thunderbolt") { return "tv" }
        if t.contains("airplay") { return "airplayaudio" }
        if t.contains("usb") { return "hifispeaker" }
        if t.contains("built") { return "laptopcomputer" }
        return "speaker.wave.2.fill"
    }

    private func postRoute() {
        // A route change ends the press: no fade re-post of the previous output's level.
        marks.cancel()
        shownVolume = nil
        let name = SensorValues.text(value(Self.device)) ?? "Output"
        let transport = SensorValues.text(value(Self.transport))
        if !deviceHasVolume {
            // Said in the wing: the keys do nothing on this output, and no number is made up.
            post(noVolumeActivity(id: "audio.route", transport: transport, seconds: IslandConstants.routeSeconds))
            return
        }
        var rows: [(label: String, value: String)] = []
        if let transport { rows.append(("Connection", transport)) }
        if let format = formatText() { rows.append(("Format", format)) }
        post(Activity(id: "audio.route", kind: .audio, lifetime: .transient(seconds: IslandConstants.routeSeconds),
                      glyph: ActivityGlyph(symbol: Self.routeSymbol(transport: transport), tint: .primary),
                      readout: .none, title: "Output", subtitle: name, rows: rows))
    }

    private func postMicMute() {
        let muted = SensorValues.flag(value(Self.inputMuted)) ?? false
        post(Activity(id: "audio.micMute", kind: .audio, lifetime: .transient(seconds: IslandConstants.micMuteSeconds),
                      glyph: ActivityGlyph(symbol: muted ? "mic.slash.fill" : "mic.fill", tint: .primary),
                      readout: .text(muted ? "Muted" : "On"), title: muted ? "Microphone muted" : "Microphone on"))
    }
}

// MARK: - Brightness

/// `display.brightness`: the built-in display's brightness as the system's own readout shows it
/// (which still shows): sun, level bar and the exact luminance ("412 nits"), updated in place and
/// gone 1.5 s after the last change. The trigger is `display.brightnessEvents`, a cheap
/// change watch in QalmSensors that runs only while this source listens; its first value (and
/// the value it holds when this source starts) is the current state, never a change. Read-only.
@MainActor final class IslandBrightnessSource: IslandActivitySource {
    static let events: MetricID = "display.brightnessEvents"
    /// Used for the bar when the event carries no slider position.
    static let referenceNits: Double = 500

    override var metrics: (event: Set<MetricID>, passive: Set<MetricID>) { ([Self.events], []) }

    private lazy var marks = IslandLevelMarks(scheduler: env.scheduler)
    private var shown: Activity?

    override func start() {
        marks.seed(last[Self.events].flatMap(BrightnessEvent.decode).map(Self.level))
    }

    override func willUninstall() { marks.cancel() }

    private static func level(_ event: (nits: Double, percent: Double?, estimated: Bool)) -> Double {
        event.percent.map { $0 / 100 } ?? min(event.nits / referenceNits, 1)
    }

    /// An external display (or any with no brightness read) never sends an event, so nothing
    /// shows: brightness is simply absent there.
    override func handle(_ batch: [MetricID: MetricValue], previous: [MetricID: MetricValue]) {
        guard changed(Self.events, batch, previous), let reading = batch[Self.events] else { return }
        guard let event = BrightnessEvent.decode(reading) else { return }
        let slider = event.percent
        let level = min(max(Self.level(event), 0), 1)
        var rows: [(label: String, value: String)] = []
        // The luminance is the value ("312 nits"); an estimate is never a plain number ("≈ 312 nits").
        let subtitle = Self.nitsText(event.nits, estimated: event.estimated)
        if let slider { rows.append(("Brightness", IslandFace.percent(slider / 100))) }
        marks.seedIfEmpty(previous[Self.events].flatMap(BrightnessEvent.decode).map(Self.level))
        let mark = marks.press(to: level) { [weak self] resting in self?.settle(resting) }
        let activity = IslandLevels.marked(
            Activity(id: "display.brightness", kind: .brightness,
                     lifetime: .transient(seconds: IslandConstants.brightnessSeconds),
                     glyph: ActivityGlyph(symbol: level < 0.5 ? "sun.min.fill" : "sun.max.fill", tint: .primary),
                     readout: .level(level), title: "Brightness", subtitle: subtitle, rows: rows), mark)
        shown = activity
        post(activity)
    }

    private func settle(_ resting: IslandLevelMark?) {
        guard let shown else { return }
        post(IslandLevels.marked(shown, resting, seconds: IslandConstants.brightnessSeconds - IslandLevels.markSeconds))
    }

    /// `[nits]`, `[nits, slider %]` or `[nits, slider %, estimated]`.
    static func decode(_ value: MetricValue) -> (nits: Double, slider: Double?)? {
        BrightnessEvent.decode(value).map { ($0.nits, $0.percent) }
    }

    /// "412 nits", or "≈ 412 nits" for an estimate.
    static func nitsText(_ nits: Double, estimated: Bool = false) -> String {
        (estimated ? "≈ " : "") + "\(Int(nits.rounded())) nits"
    }
}

// MARK: - Privacy

/// `privacy.mic` and `privacy.camera`: ongoing while in use, plus a 3 s start transient.
///
/// The microphone names WHICH app, for any app: Core Audio's process objects (with PIDs, read
/// when `audio.clients` changes) resolved by `IslandAppDirectory` (helpers to their app, unbundled processes to their
/// cleaned name). Several apps read as the most recent one "+N". The camera has no public per-app
/// signal (CoreMediaIO reports only "running somewhere"), so it is never attributed on its own.
///
/// `privacy.call`: the camera on while exactly one app both records and plays sound is that
/// app's call, with a stopwatch from when it began (the view counts up; no timer here). Once
/// formed it lasts while that app holds the mic: the camera going off and on, or another app
/// joining the mic, neither ends it nor restarts its clock. It stands in for the camera; other
/// mic users still show. A macOS daemon never forms one. An app that quits ends what it held.
@MainActor final class IslandPrivacySource: IslandActivitySource {
    static let mic: MetricID = "audio.input.inUse"
    static let camera: MetricID = "camera.inUse"
    static let clients: MetricID = "audio.clients"
    static let muteVerb = "control.setMicMute"
    static let callID = "privacy.call"

    /// Identity key → when it was first seen holding the mic (a counter: recency, no clock).
    private var seenOrder: [String: Int] = [:]
    private var nextOrder = 0
    /// PIDs of apps that terminated while Core Audio still listed them.
    private var gonePIDs: Set<Int32> = []
    /// The call shown: its app and start.
    private(set) var call: (key: String, since: Date)?
    private var terminationToken: ObservationToken?
    private var changesToken: ObservationToken?

    override var metrics: (event: Set<MetricID>, passive: Set<MetricID>) {
        ([Self.mic, Self.camera], [Self.clients])
    }

    override func start() {
        terminationToken = apps.observeTermination { [weak self] pid in self?.appTerminated(pid) }
        // An off-main audio or app read landed: the holders may have names now.
        changesToken = apps.observeChanges { [weak self] in
            self?.sync(announceStart: false, batch: [:], previous: [:], refresh: true)
        }
        sync(announceStart: false, batch: [:], previous: [:])
    }

    override func resync() {
        sync(announceStart: false, batch: [:], previous: [:])
    }

    override func willUninstall() {
        terminationToken = nil
        changesToken = nil
        seenOrder = [:]
        gonePIDs = []
        call = nil
    }

    override func handle(_ batch: [MetricID: MetricValue], previous: [MetricID: MetricValue]) {
        sync(announceStart: true, batch: batch, previous: previous)
    }

    private func appTerminated(_ pid: Int32) {
        gonePIDs.insert(pid)
        // Nothing to re-check while nothing about the mic shows.
        guard call != nil || isPosted("privacy.mic") else { return }
        sync(announceStart: false, batch: [:], previous: [:], refresh: true)
    }

    /// Only qalm's own process (its PID or bundle ID): a process qalm started still shows.
    private func isOwn(_ process: IslandAudioProcess) -> Bool {
        if let pid = process.pid, pid == env.ownPID { return true }
        guard let own = env.ownBundleID, let bundleID = process.bundleID else { return false }
        return bundleID == own || IslandMediaSource.owningApp(bundleID) == own
    }

    /// Apps holding the microphone now, most recent first; the keys of those that also play
    /// sound (a call has both directions); and whether the flag is not news (only qalm itself
    /// records, or every listed process has quit).
    private func micApps() -> (apps: [IslandAppIdentity], twoWay: Set<String>, quiet: Bool) {
        let all = apps.audioProcesses(clients: value(Self.clients), date: env.hub.latest(Self.clients)?.date)
        gonePIDs.formIntersection(Set(all.compactMap(\.pid)))
        var list: [IslandAppIdentity] = []
        var outputs: Set<String> = []
        var skipped = false
        for entry in all {
            if let pid = entry.pid, gonePIDs.contains(pid) { skipped = skipped || entry.input; continue }
            // qalm itself recording (the live waveform's tap) is never "the microphone in use".
            if isOwn(entry) { skipped = skipped || entry.input; continue }
            guard let identity = apps.identity(pid: entry.pid, bundleID: entry.bundleID) else { continue }
            if entry.output { outputs.insert(identity.key) }
            if entry.input, !list.contains(where: { $0.key == identity.key }) { list.append(identity) }
        }
        for identity in list where seenOrder[identity.key] == nil {
            seenOrder[identity.key] = nextOrder
            nextOrder += 1
        }
        let keys = Set(list.map(\.key))
        seenOrder = seenOrder.filter { keys.contains($0.key) }
        list.sort { (seenOrder[$0.key] ?? 0) > (seenOrder[$1.key] ?? 0) }
        return (list, outputs.intersection(keys), list.isEmpty && skipped)
    }

    /// "Zoom", "⁨Zoom⁩ +1" (the name isolated, so a right-to-left name keeps its order).
    static func appsText(_ apps: [IslandAppIdentity]) -> String? {
        guard let first = apps.first else { return nil }
        return apps.count > 1 ? "\u{2068}\(first.name)\u{2069} +\(apps.count - 1)" : first.name
    }

    private func muteActions() -> [ActivityAction] {
        guard env.verbs.verb(Self.muteVerb) != nil else { return [] }
        return [ActivityAction(id: "privacy.mic.mute", title: "Mute Microphone", symbol: "mic.slash") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.env.verbs.run(Self.muteVerb, ["muted": .flag(true)], context: VerbContext(initiator: .user))
            }
        }]
    }

    private func sync(announceStart: Bool, batch: [MetricID: MetricValue], previous: [MetricID: MetricValue],
                      refresh: Bool = false) {
        let (holders, twoWay, quiet) = micApps()
        let micOn = (SensorValues.flag(value(Self.mic)) ?? false) && !quiet
        let camOn = SensorValues.flag(value(Self.camera)) ?? false
        // A start counts only against a known earlier "off" (the first reading is the current state).
        let micStarted = announceStart && micOn && SensorValues.flag(previous[Self.mic]) == false && batch[Self.mic] != nil
        let camStarted = announceStart && camOn && SensorValues.flag(previous[Self.camera]) == false && batch[Self.camera] != nil
        let listChanged = refresh || batch[Self.clients] != nil

        // A call lasts while its app holds the mic: the camera going off and on, or dictation or
        // another app joining the mic, never ends it or restarts its clock.
        if let current = call, !(micOn && holders.contains(where: { $0.key == current.key })) {
            call = nil
            end(Self.callID)
        }
        var fresh = false
        // It forms only from one app that records AND plays (a two-way call) while the camera
        // runs; never from a macOS daemon.
        if call == nil, micOn, camOn, holders.count == 1, let app = holders.first, !app.isSystem, twoWay.contains(app.key) {
            call = (app.key, env.now())
            fresh = true
        }
        if let current = call, let app = holders.first(where: { $0.key == current.key }) {
            end("privacy.camera")
            let activity = Activity(id: Self.callID, kind: .privacy, lifetime: .ongoing,
                                    glyph: ActivityGlyph(symbol: "video.fill", tint: .normal),
                                    readout: .stopwatch(since: current.since), title: app.name, subtitle: "On a call",
                                    rows: [("App", app.name)], actions: muteActions())
            if fresh || !isPosted(Self.callID) {
                post(activity)
                IslandAppPresence.set(app, for: Self.callID)
            }
            if fresh, micStarted || camStarted {
                post(startTransient(activity, id: Self.callID + ".started"))
                IslandAppPresence.set(app, for: Self.callID + ".started", until: startNoticeEnd)
            }
            // Others on the mic meanwhile (dictation) still show, without the call's app.
            postMic(holders.filter { $0.key != current.key }, force: listChanged, started: false)
            return
        }

        if micOn {
            postMic(holders, force: listChanged, started: micStarted)
        } else {
            end("privacy.mic")
        }
        if camOn {
            let activity = Activity(id: "privacy.camera", kind: .privacy, lifetime: .ongoing,
                                    glyph: ActivityGlyph(symbol: "video.fill", tint: .normal), readout: .text("Live"),
                                    title: "Camera in use")
            if !isPosted("privacy.camera") { post(activity) }
            if camStarted { post(startTransient(activity, id: "privacy.camera.started")) }
        } else {
            end("privacy.camera")
        }
    }

    /// `privacy.mic` for `holders` (ended when a call holds the mic alone).
    private func postMic(_ holders: [IslandAppIdentity], force: Bool, started: Bool) {
        if call != nil, holders.isEmpty {
            end("privacy.mic")
            return
        }
        let names = holders.map(\.name)
        let rows: [(label: String, value: String)] = names.isEmpty ? [] : [("Apps", names.joined(separator: ", "))]
        let activity = Activity(id: "privacy.mic", kind: .privacy, lifetime: .ongoing,
                                glyph: ActivityGlyph(symbol: "mic.fill", tint: .caution), readout: .text("Live"),
                                title: "Microphone in use", subtitle: Self.appsText(holders), rows: rows,
                                actions: muteActions())
        if !isPosted("privacy.mic") || force || started {
            post(activity)
            IslandAppPresence.set(holders.first, for: "privacy.mic")
        }
        if started {
            post(startTransient(activity, id: "privacy.mic.started"))
            IslandAppPresence.set(holders.first, for: "privacy.mic.started", until: startNoticeEnd)
        }
    }

    /// When a start notice posted now runs out (its app identity goes with it).
    private var startNoticeEnd: Date { env.now().addingTimeInterval(IslandConstants.privacyStartSeconds) }

    private func startTransient(_ activity: Activity, id: String) -> Activity {
        Activity(id: id, kind: .privacy, lifetime: .transient(seconds: IslandConstants.privacyStartSeconds),
                 glyph: activity.glyph, readout: activity.readout, title: activity.title, subtitle: activity.subtitle,
                 rows: activity.rows, actions: activity.actions)
    }
}

// MARK: - Bluetooth

/// `bluetooth.connected`: transient 4 s when a Bluetooth audio device connects.
@MainActor final class IslandBluetoothSource: IslandActivitySource {
    static let events: MetricID = "bluetooth.connectEvents"
    static let battery: MetricID = "bluetooth.device.battery"

    /// The event the hub held when this source was installed: replaying it is not news.
    private var stale: MetricReading?

    override var metrics: (event: Set<MetricID>, passive: Set<MetricID>) {
        ([Self.events], [Self.battery])
    }

    override func start() {
        stale = env.hub.latest(Self.events)
    }

    override func handle(_ batch: [MetricID: MetricValue], previous: [MetricID: MetricValue]) {
        guard let event = batch[Self.events] else { return }
        if let stale, stale.value == event, env.hub.latest(Self.events)?.date == stale.date {
            self.stale = nil
            return
        }
        stale = nil
        guard case .connected(let name)? = SensorValues.bluetoothEvent(event) else { return }
        let battery = SensorValues.bluetoothBattery(value(Self.battery), device: name)
        var rows: [(label: String, value: String)] = []
        if let b = battery {
            if let v = b.main { rows.append(("Battery", Self.percentText(Double(v)))) }
            if let v = b.left { rows.append(("Left", Self.percentText(Double(v)))) }
            if let v = b.right { rows.append(("Right", Self.percentText(Double(v)))) }
            if let v = b.caseLevel { rows.append(("Case", Self.percentText(Double(v)))) }
        }
        let symbol = name.lowercased().contains("airpods") ? "airpods" : "headphones"
        post(Activity(id: "bluetooth.connected", kind: .bluetooth,
                      lifetime: .transient(seconds: IslandConstants.bluetoothSeconds),
                      glyph: ActivityGlyph(symbol: symbol, tint: .accent),
                      readout: battery?.summary.map { .text(Self.percentText(Double($0))) } ?? .none,
                      title: name, subtitle: "Connected", rows: rows))
    }
}

// MARK: - Focus

/// `focus.active` while a Focus is on, if the hub has `system.focus` (open point 5).
@MainActor final class IslandFocusSource: IslandActivitySource {
    static let metric: MetricID = "system.focus"
    var postsActivity = true {
        didSet { if postsActivity != oldValue { sync() } }
    }
    var onChange: (@MainActor (Bool) -> Void)?

    override var metrics: (event: Set<MetricID>, passive: Set<MetricID>) { ([Self.metric], []) }

    override func start() { sync() }

    override func resync() { sync() }

    override func handle(_ batch: [MetricID: MetricValue], previous: [MetricID: MetricValue]) {
        if batch[Self.metric] != nil { sync() }
    }

    private func sync() {
        let state = SensorValues.focus(value(Self.metric))
        let active = state?.active ?? false
        onChange?(active)
        if active, postsActivity {
            post(Activity(id: "focus.active", kind: .focus, lifetime: .ongoing,
                          glyph: ActivityGlyph(symbol: "moon.fill", tint: .muted), readout: .none,
                          title: state?.name ?? "Focus"))
        } else {
            end("focus.active")
        }
    }
}
