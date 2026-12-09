import AppKit
import Foundation
import Observation
import QalmCore

/// State behind Settings > Sensors (spec 11.1): the switches, what "Undocumented sensors" adds,
/// and the quarantine. Pure enough to unit-test with a hub on fakes.
@MainActor @Observable final class SensorsPaneModel {
    struct Leaf: Identifiable, Equatable {
        let id: MetricID
        let verified: Bool
    }

    enum ProbeState: Equatable {
        case active          // in the catalogue now
        case hidden          // constructed but nothing works on this Mac, or verification pending
        case off             // "Undocumented sensors" is off
        case quarantined     // switched off by the breaker; "Try again"
        case sensorsOff      // the whole feature is off
    }

    struct Row: Identifiable, Equatable {
        let id: String
        let title: String
        let sourceClass: String          // "U" or "X"
        let leaves: [Leaf]
        let state: ProbeState
    }

    private let settings: any SettingsStoring
    private let permissions: (any PermissionChecking)?
    private let hubProvider: @MainActor () -> LiveSensorHub?
    private(set) var rows: [Row] = []
    private var tokens: [ObservationToken] = []
    private var catalogToken: ObservationToken?
    private var activeToken: ObservationToken?
    @ObservationIgnored private weak var observedHub: LiveSensorHub?

    init(settings: any SettingsStoring, permissions: (any PermissionChecking)?,
         hub: @escaping @MainActor () -> LiveSensorHub?) {
        self.settings = settings
        self.permissions = permissions
        self.hubProvider = hub
        for key in [SettingKey<Bool>.featureEnabled(.sensors), SettingKey<Bool>.sensorsUndocumented,
                    SettingKey<Bool>.sensorsShowWiFiName, SettingKey<Bool>.sensorsAllBluetoothDevices] {
            tokens.append(settings.observe(key) { [weak self] _ in self?.refresh() })
        }
        // A grant made in System Settings shows up when the user comes back; no polling.
        activeToken = NotificationObserving.onMain(NSApplication.didBecomeActiveNotification) { [weak self] in
            self?.refresh()
        }
        refresh()
    }

    convenience init(context: AppContext) {
        self.init(settings: context.settings, permissions: context.permissions) { [weak context] in
            context?.sensors as? LiveSensorHub
        }
    }

    // MARK: Switches

    // Mirrors of the settings, so SwiftUI tracks them; `refresh` keeps them current.
    private var sensorsOnMirror = true
    private var undocumentedMirror = true
    private var wifiNameMirror = false
    private var allBluetoothMirror = false

    /// Read-only here: the one switch for Sensors lives with the other features' switches.
    var sensorsEnabled: Bool { sensorsOnMirror }

    var undocumented: Bool {
        get { undocumentedMirror }
        set { settings.set(SettingKey<Bool>.sensorsUndocumented, newValue) }
    }

    /// Opt-in; asks for Location the first time it is switched on (C14). Without the permission
    /// the Wi-Fi name stays hidden and every other Wi-Fi reading still works.
    var showWiFiName: Bool {
        get { wifiNameMirror }
        set {
            settings.set(SettingKey<Bool>.sensorsShowWiFiName, newValue)
            if newValue, permissions?.status(.location) == .notDetermined { permissions?.request(.location) }
        }
    }

    /// Opt-in; lists every Bluetooth device, not just the ones connected. macOS asks for Bluetooth
    /// access the first time it is switched on.
    var allBluetoothDevices: Bool {
        get { allBluetoothMirror }
        set {
            settings.set(SettingKey<Bool>.sensorsAllBluetoothDevices, newValue)
            if newValue, permissions?.status(.bluetooth) == .notDetermined { permissions?.request(.bluetooth) }
        }
    }

    // Location status as of the last `refresh` (so SwiftUI tracks it); refreshed when the user comes
    // back from System Settings.
    private(set) var locationStatusMirror: PermissionStatus = .notDetermined

    var locationGranted: Bool { locationStatusMirror == .granted }
    /// macOS will not ask again: the only way to allow it is System Settings.
    var locationDenied: Bool { locationStatusMirror == .denied }

    func openLocationSettings() { permissions?.openSystemSettings(for: .location) }

    // MARK: Rows

    func refresh() {
        sensorsOnMirror = settings.get(.featureEnabled(.sensors))
        undocumentedMirror = settings.get(SettingKey<Bool>.sensorsUndocumented)
        wifiNameMirror = settings.get(SettingKey<Bool>.sensorsShowWiFiName)
        allBluetoothMirror = settings.get(SettingKey<Bool>.sensorsAllBluetoothDevices)
        locationStatusMirror = permissions?.status(.location) ?? .notDetermined
        let hub = hubProvider()
        if hub !== observedHub {
            observedHub = hub
            catalogToken = hub?.observeCatalog { [weak self] in self?.refresh() }
        }
        rows = Self.rows(factories: hub?.probeFactories ?? ProbeRegistry.all,
                         catalog: Set(hub?.catalog.map(\.id) ?? []),
                         probeOf: { hub?.probe(of: $0) },
                         quarantined: Set(hub?.quarantine?.quarantinedProbes ?? []),
                         sensorsOn: settings.get(.featureEnabled(.sensors)) && hub != nil,
                         undocumentedOn: settings.get(SettingKey<Bool>.sensorsUndocumented))
        rows.append(Self.forceRow(quarantined: hub?.quarantine?.isQuarantined(LiveTrackpadForce.probeID) ?? false,
                                  sensorsOn: hub != nil && sensorsOnMirror, undocumentedOn: undocumentedMirror,
                                  available: (hub?.force.isAvailable) ?? false))
    }

    /// The force stream is not a catalogue probe but follows the same switch and breaker.
    static func forceRow(quarantined: Bool, sensorsOn: Bool, undocumentedOn: Bool, available: Bool) -> Row {
        let state: ProbeState = !sensorsOn ? .sensorsOff : !undocumentedOn ? .off
            : quarantined ? .quarantined : available ? .active : .hidden
        return Row(id: LiveTrackpadForce.probeID, title: "Trackpad force for the scale",
                   sourceClass: "X", leaves: [Leaf(id: "trackpad.force", verified: false)], state: state)
    }

    /// Every undocumented probe with its leaves (U and X tags, verified or not) and its state.
    static func rows(factories: [ProbeFactory], catalog: Set<MetricID>, probeOf: (MetricID) -> String?,
                     quarantined: Set<String>, sensorsOn: Bool, undocumentedOn: Bool) -> [Row] {
        factories.filter(\.isUndocumented).map { f in
            let leaves = f.metricIDs.map { Leaf(id: $0, verified: MetricTaxonomy.leaf($0)?.status == .verified) }
            let state: ProbeState
            if !sensorsOn { state = .sensorsOff }
            else if !undocumentedOn { state = .off }
            else if quarantined.contains(f.id) { state = .quarantined }
            else if f.metricIDs.contains(where: { catalog.contains($0) && probeOf($0) == f.id }) { state = .active }
            else { state = .hidden }
            return Row(id: f.id, title: displayTitle(forProbe: f.id, fallback: f.title), sourceClass: f.sourceClass, leaves: leaves, state: state)
        }
    }

    /// What Settings shows for a probe. The factory titles name frameworks (for Diagnostics);
    /// these say what the reading is in plain words.
    static let displayTitles: [String: String] = [
        "cpu.clusters": "CPU core groups and speeds",
        "cpu.top": "Busiest apps by CPU",
        "gpu.accelerator": "Graphics load",
        "soc.ioreport": "CPU, graphics and chip power and speed",
        "display.backlight": "Display brightness",
        "display.brightnessWatch": "Display brightness changes",
        "display.corebrightness": "True Tone and Night Shift",
        "display.registry": "Ambient light and display details",
        "keyboard.backlight": "Keyboard backlight",
        "lid": "Lid open or closed, and its angle",
        "trackpad.multitouch": "Trackpad details",
        "memory.pressure": "Memory pressure",
        "battery.electrical": "Battery and system power",
        "battery.registry": "Battery health and charger",
        "security.cli.xprotect": "XProtect version",
        "storage.identity": "SSD model and firmware",
        "storage.smart": "SSD health",
        "storage.throughput": "Disk speed",
        "system.serialMask": "Serial number (partly hidden)",
        "system.wakeInfo": "Last sleep, wake and why",
        "thermal.hid": "Chip and SSD temperatures",
        "smc": "Temperatures and power",
        "thermal.pressure": "Heat pressure",
    ]

    static func displayTitle(forProbe id: String, fallback: String) -> String {
        displayTitles[id] ?? fallback
    }

    var quarantinedRows: [Row] { rows.filter { $0.state == .quarantined } }

    /// "Try again" for one quarantined probe.
    func retry(_ probeID: String) {
        hubProvider()?.retry(probeID)
        refresh()
    }
}
