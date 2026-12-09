import Foundation
import QalmCore

// The triggers of spec 10B.2 as data: each is an edge on one taxonomy leaf (or a one-shot
// timer). The catalogue knows the leaf, the parameters the editor asks for, and the predicate;
// `TriggerEvaluator` turns predicates into edges with hysteresis.

/// Latest known values by leaf, as the engine has seen them.
typealias LeafValues = [MetricID: MetricValue]

/// Where a trigger sits in the picker (10B.2 groups).
public enum TriggerGroup: String, CaseIterable, Sendable {
    case power = "Power", thermal = "Thermal", display = "Display", audio = "Audio"
    case connectivity = "Connectivity", system = "System", app = "App", storage = "Storage"
    case time = "Time", calendar = "Calendar"
}

public struct TriggerParamSpec: Sendable {
    public enum Kind: Sendable { case number(ClosedRange<Double>), text, choice([String]), time, weekdays }
    public let key: String
    public let title: String
    public let kind: Kind
    public let defaultValue: Scalar?
    public let isRequired: Bool

    init(_ key: String, _ title: String, _ kind: Kind, default defaultValue: Scalar? = nil, required: Bool = false) {
        self.key = key
        self.title = title
        self.kind = kind
        self.defaultValue = defaultValue
        self.isRequired = required
    }
}

/// What the predicate says about the current values.
enum PredicateState: Sendable, Equatable {
    case on          // the trigger's condition holds
    case off         // it clearly does not (re-arms the edge)
    case band        // inside a hysteresis band: no change either way
    case unknown     // no usable value yet

    static func of(_ condition: Bool?) -> PredicateState {
        guard let condition else { return .unknown }
        return condition ? .on : .off
    }
}

public struct TriggerKind: Sendable, Identifiable {
    public enum Mode: Sendable {
        /// Fires on false to true of a predicate, with optional hysteresis.
        case predicate
        /// Fires when a new member appears in a list leaf (device connected, app launched, volume mounted).
        case appeared
        /// Fires when a member leaves a list leaf (app quit, volume unmounted).
        case disappeared
        /// Every reading of an event leaf that matches is one firing (AirPods connected).
        case event
        /// A one-shot timer to the next time of day.
        case clock
        /// A one-shot timer every N hours.
        case interval
        /// A one-shot timer N minutes after the last input.
        case idle
        /// A one-shot timer to the start of the next calendar event.
        case calendar
    }

    public let id: String
    public let group: TriggerGroup
    public let title: String
    public let leaves: [MetricID]
    public let params: [TriggerParamSpec]
    public let mode: Mode
    /// Shown in the editor under the picker.
    public let note: String?
    /// The permission the leaf needs, if any: without it the rule shows "Needs Location".
    public let permission: Permission?
    let predicate: (@Sendable (Trigger, LeafValues) -> PredicateState)?
    /// For `.appeared`, `.disappeared` and `.event`: does this name match the trigger's filter?
    let filter: (@Sendable (Trigger, String) -> Bool)?
    let sentence: @Sendable (Trigger) -> String

    public func words(for trigger: Trigger) -> String { sentence(trigger) }
}

// MARK: - Value interpretation
// The taxonomy fixes a leaf's type (0A), not its text. These readers are tolerant so a probe
// that says "AC Power" or "ac" works the same.

enum LeafValue {
    static func number(_ value: MetricValue?) -> Double? {
        switch value {
        case .number(let v): v
        case .text(let s): Double(s.trimmingCharacters(in: .whitespaces))
        default: nil
        }
    }

    static func text(_ value: MetricValue?) -> String? {
        switch value {
        case .text(let s): s
        case .number(let v): Scalar.number(v).text
        case .flag(let b): b ? "true" : "false"
        case .vector(let v): v.map { Scalar.number($0).text }.joined(separator: ",")
        case nil: nil
        }
    }

    static func flag(_ value: MetricValue?) -> Bool? {
        switch value {
        case .flag(let b): b
        case .number(let v): v != 0
        case .text(let s):
            switch s.lowercased() {
            case "true", "yes", "on", "1": true
            case "false", "no", "off", "0": false
            default: nil
            }
        default: nil
        }
    }

    /// The members of a list leaf: newline-separated text (or comma-separated when there is no newline).
    static func items(_ value: MetricValue?) -> [String]? {
        switch value {
        case .text(let s):
            let separator: Character = s.contains("\n") ? "\n" : ","
            return s.split(separator: separator).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        case .vector(let v): return v.map { Scalar.number($0).text }
        case .number, .flag: return nil
        case nil: return nil
        }
    }

    /// The members of a list leaf by its real probe format (`items` is the generic reader):
    /// - `system.runningApps`: `"12 apps: A, B, +3 more"` or `"0 apps"`; the count prefix and the
    ///   `+N more` tail are not apps.
    /// - `storage.volumes`: `"Macintosh HD (245 GB) · Backup (1 TB)"`; the names, without capacities.
    /// - `audio.devices` is comma-joined and takes the generic reader.
    static func items(_ value: MetricValue?, leaf: MetricID) -> [String]? {
        guard case .text(let text)? = value, !text.contains("\n") else { return items(value) }
        switch leaf.rawValue {
        case "system.runningApps":
            var body = Substring(text)
            if let colon = text.firstIndex(of: ":"), text[..<colon].hasSuffix("apps") || text[..<colon].hasSuffix("app") {
                body = text[text.index(after: colon)...]
            } else if text.trimmingCharacters(in: .whitespaces).hasSuffix("apps") || text.hasPrefix("0 ") {
                return []
            }
            return body.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !($0.hasPrefix("+") && $0.hasSuffix("more")) }
        case "storage.volumes":
            return text.components(separatedBy: " · ").map { entry in
                var name = entry.trimmingCharacters(in: .whitespaces)
                if name.hasSuffix(")"), let open = name.range(of: " (", options: .backwards) { name = String(name[..<open.lowerBound]) }
                return name
            }.filter { !$0.isEmpty }
        default:
            return items(value)
        }
    }

    static func count(_ value: MetricValue?) -> Int? {
        switch value {
        case .vector(let v): return v.count
        case .number(let v): return Int(v)
        case .flag(let b): return b ? 1 : 0
        case .text(let s):
            let t = s.trimmingCharacters(in: .whitespaces).lowercased()
            if t.isEmpty || t.hasPrefix("none") { return 0 }
            if let n = Int(t) { return n }
            // `display.external.list`: "2 · LG 3840 × 2160 @ 60 Hz; Dell ...": the count leads.
            if let lead = t.components(separatedBy: " ").first, let n = Int(lead), t.dropFirst(lead.count).hasPrefix(" ·") { return n }
            return items(value)?.count
        case nil: return nil
        }
    }

    /// 0 nominal, 1 fair, 2 serious, 3 critical.
    static func thermalRank(_ value: MetricValue?) -> Int? {
        switch value {
        case .number(let v): return Int(v)
        case .text(let s): return thermalRank(named: s)
        default: return nil
        }
    }

    static func thermalRank(named name: String) -> Int? {
        switch name.lowercased() {
        case "nominal": 0
        case "fair": 1
        case "serious": 2
        case "critical": 3
        default: nil
        }
    }

    static func matches(_ filter: String?, _ candidate: String) -> Bool {
        guard let filter = filter?.trimmingCharacters(in: .whitespaces), !filter.isEmpty else { return true }
        return candidate.localizedCaseInsensitiveContains(filter)
    }
}

// MARK: - The catalogue

public enum TriggerCatalog {
    /// Hysteresis for thresholds: "below 20%" re-arms at 22% (10B.2).
    static let hysteresis = 2.0
    static let bytesPerGB = 1_000_000_000.0

    public static func kind(_ id: String) -> TriggerKind? { byID[id] }

    public static let all: [TriggerKind] = [
        // Power
        simple("power.pluggedIn", .power, "Plugged in", "power.source",
               "Power adapter connected") { isOnAdapter($0) },
        simple("power.unplugged", .power, "Unplugged", "power.source",
               "Power adapter disconnected") { isOnAdapter($0).map { !$0 } },
        threshold("battery.below", .power, "Battery below", "battery.percent", key: "percent", title: "Percent",
                  range: 1...99, defaultValue: 20, below: true, unit: "%"),
        threshold("battery.above", .power, "Battery above", "battery.percent", key: "percent", title: "Percent",
                  range: 1...99, defaultValue: 80, below: false, unit: "%"),
        threshold("charger.below", .power, "Charger below", "power.adapter.watts", key: "watts", title: "Watts",
                  range: 1...240, defaultValue: 30, below: true, unit: " W"),
        // Thermal
        TriggerKind(
            id: "thermal.reaches", group: .thermal, title: "Thermal state reaches", leaves: ["thermal.state"],
            params: [TriggerParamSpec("level", "Level", .choice(["fair", "serious", "critical"]), default: .string("serious"))],
            mode: .predicate, note: nil, permission: nil,
            predicate: { trigger, values in
                let level = LeafValue.thermalRank(named: trigger.params["level"]?.string ?? "serious") ?? 2
                return .of(LeafValue.thermalRank(values["thermal.state"]).map { $0 >= level })
            }, filter: nil,
            sentence: { "Thermal state reaches \($0.params["level"]?.text ?? "serious")" }),
        // Display
        simple("display.externalConnected", .display, "External display connected", "display.external.list",
               "External display connected") { LeafValue.count($0).map { $0 > 0 } },
        simple("display.externalDisconnected", .display, "External display disconnected", "display.external.list",
               "External display disconnected") { LeafValue.count($0).map { $0 == 0 } },
        simple("lid.closed", .display, "Lid closed", "lid.closed", "Lid closed",
               note: "A lid close without an external display sleeps the Mac, so this rule effectively runs at the next wake.") {
            LeafValue.flag($0)
        },
        simple("lid.opened", .display, "Lid opened", "lid.closed", "Lid opened") { LeafValue.flag($0).map { !$0 } },
        // Audio
        listTrigger("audio.outputConnected", .audio, "Audio device connected", "audio.devices", mode: .appeared,
                    paramKey: "name", paramTitle: "Device name (blank for any)",
                    sentence: { t in
                        let name = t.params["name"]?.text ?? ""
                        return name.isEmpty ? "An audio device connects" : "\(name) connects"
                    }),
        TriggerKind(
            id: "audio.airpodsConnected", group: .audio, title: "AirPods connected", leaves: ["bluetooth.connectEvents"],
            params: [], mode: .event, note: nil, permission: nil, predicate: nil,
            filter: { _, name in
                let lower = name.lowercased()
                return lower.contains("airpods") && !lower.contains("disconnect")
            },
            sentence: { _ in "AirPods connect" }),
        simple("mic.started", .audio, "Microphone starts being used", "audio.input.inUse",
               "Microphone starts being used") { LeafValue.flag($0) },
        simple("mic.stopped", .audio, "Microphone stops being used", "audio.input.inUse",
               "Microphone stops being used") { LeafValue.flag($0).map { !$0 } },
        // Connectivity
        TriggerKind(
            id: "wifi.joined", group: .connectivity, title: "Joined Wi-Fi network", leaves: ["wifi.ssid"],
            params: [TriggerParamSpec("ssid", "Network name", .text, required: true)],
            mode: .predicate, note: "Needs the Location permission to read the network name.", permission: .location,
            predicate: { trigger, values in
                let ssid = trigger.params["ssid"]?.text ?? ""
                return .of(LeafValue.text(values["wifi.ssid"]).map { $0.caseInsensitiveCompare(ssid) == .orderedSame })
            }, filter: nil,
            sentence: { "Joined Wi-Fi \($0.params["ssid"]?.text ?? "")" }),
        TriggerKind(
            id: "wifi.left", group: .connectivity, title: "Left Wi-Fi network", leaves: ["wifi.ssid"],
            params: [TriggerParamSpec("ssid", "Network name", .text, required: true)],
            mode: .predicate, note: "Needs the Location permission to read the network name.", permission: .location,
            predicate: { trigger, values in
                let ssid = trigger.params["ssid"]?.text ?? ""
                return .of(LeafValue.text(values["wifi.ssid"]).map { $0.caseInsensitiveCompare(ssid) != .orderedSame })
            }, filter: nil,
            sentence: { "Left Wi-Fi \($0.params["ssid"]?.text ?? "")" }),
        simple("vpn.up", .connectivity, "VPN up", "network.vpn", "VPN connects") { LeafValue.flag($0) },
        simple("vpn.down", .connectivity, "VPN down", "network.vpn", "VPN disconnects") { LeafValue.flag($0).map { !$0 } },
        // System
        simple("system.wake", .system, "Wake", "system.sleepState", "Mac wakes") { isAsleep($0).map { !$0 } },
        simple("system.sleep", .system, "Sleep", "system.sleepState", "Mac goes to sleep") { isAsleep($0) },
        simple("system.locked", .system, "Screen locked", "system.sessionLocked", "Screen locks") { isLocked($0) },
        simple("system.unlocked", .system, "Screen unlocked", "system.sessionLocked", "Screen unlocks") { isLocked($0).map { !$0 } },
        TriggerKind(
            id: "idle.for", group: .system, title: "Idle for", leaves: ["system.idleTime"],
            params: [TriggerParamSpec("minutes", "Minutes", .number(1...600), default: .number(30), required: true)],
            mode: .idle, note: "One timer, set for N minutes after the last input; it exists only while this rule is enabled.",
            permission: nil, predicate: nil, filter: nil,
            sentence: { "Idle for \($0.params["minutes"]?.text ?? "30") minutes" }),
        // App
        listTrigger("app.launched", .app, "App launched", "system.runningApps", mode: .appeared,
                    paramKey: "app", paramTitle: "App name (blank for any)",
                    sentence: { t in
                        let app = t.params["app"]?.text ?? ""
                        return app.isEmpty ? "An app launches" : "\(app) launches"
                    }),
        listTrigger("app.quit", .app, "App quit", "system.runningApps", mode: .disappeared,
                    paramKey: "app", paramTitle: "App name (blank for any)",
                    sentence: { t in
                        let app = t.params["app"]?.text ?? ""
                        return app.isEmpty ? "An app quits" : "\(app) quits"
                    }),
        TriggerKind(
            id: "app.frontmost", group: .app, title: "App became frontmost", leaves: ["system.frontmostApp"],
            params: [TriggerParamSpec("app", "App name", .text, required: true)],
            mode: .predicate, note: nil, permission: nil,
            predicate: { trigger, values in
                .of(LeafValue.text(values["system.frontmostApp"]).map { LeafValue.matches(trigger.params["app"]?.text, $0) })
            }, filter: nil,
            sentence: { "\($0.params["app"]?.text ?? "An app") becomes frontmost" }),
        // Storage
        listTrigger("storage.mounted", .storage, "Volume mounted", "storage.volumes", mode: .appeared,
                    paramKey: "name", paramTitle: "Volume name (blank for any)",
                    sentence: { t in
                        let name = t.params["name"]?.text ?? ""
                        return name.isEmpty ? "A volume mounts" : "\(name) mounts"
                    }),
        listTrigger("storage.unmounted", .storage, "Volume unmounted", "storage.volumes", mode: .disappeared,
                    paramKey: "name", paramTitle: "Volume name (blank for any)",
                    sentence: { t in
                        let name = t.params["name"]?.text ?? ""
                        return name.isEmpty ? "A volume unmounts" : "\(name) unmounts"
                    }),
        TriggerKind(
            id: "storage.freeBelow", group: .storage, title: "Free space below", leaves: ["storage.available"],
            params: [TriggerParamSpec("gb", "Gigabytes", .number(1...2000), default: .number(20), required: true)],
            mode: .predicate,
            note: "Checked on wake and when disks change, plus the hub's ambient tick when it is already running for something else.",
            permission: nil,
            predicate: { trigger, values in
                let limit = (trigger.params["gb"]?.number ?? 20) * bytesPerGB
                guard let free = LeafValue.number(values["storage.available"]) else { return .unknown }
                if free < limit { return .on }
                return free >= limit + hysteresis * bytesPerGB ? .off : .band
            }, filter: nil,
            sentence: { "Free space below \($0.params["gb"]?.text ?? "20") GB" }),
        // Time
        TriggerKind(
            id: "time.at", group: .time, title: "At a time", leaves: ["system.clock"],
            params: [TriggerParamSpec("time", "Time", .time, default: .string("18:00"), required: true),
                     TriggerParamSpec("weekdays", "Weekdays (blank for every day)", .weekdays)],
            mode: .clock, note: nil, permission: nil, predicate: nil, filter: nil,
            sentence: { t in
                let days = Schedule.weekdays(from: t.params["weekdays"]?.text ?? "")
                return "At \(t.params["time"]?.text ?? "18:00")" + (days.isEmpty ? "" : " on " + Schedule.weekdayNames(days))
            }),
        TriggerKind(
            id: "time.every", group: .time, title: "Every N hours", leaves: ["system.clock"],
            params: [TriggerParamSpec("hours", "Hours", .number(1...168), default: .number(1), required: true)],
            mode: .interval, note: nil, permission: nil, predicate: nil, filter: nil,
            sentence: { "Every \($0.params["hours"]?.text ?? "1") hours" }),
        // Calendar
        TriggerKind(
            id: "calendar.eventStarts", group: .calendar, title: "A calendar event starts", leaves: ["system.calendar.nextEvent"],
            params: [TriggerParamSpec("minutesBefore", "Minutes before", .number(0...240), default: .number(0)),
                     TriggerParamSpec("calendar", "Calendar (blank for any)", .text),
                     TriggerParamSpec("title", "Title contains (blank for any)", .text)],
            mode: .calendar, note: "Needs the Calendar permission (opt-in).", permission: .calendar,
            predicate: nil,
            filter: { trigger, text in
                let parts = text.components(separatedBy: "\t")
                let title = parts.count > 1 ? parts[1] : text
                let calendar = parts.count > 2 ? parts[2] : ""
                return LeafValue.matches(trigger.params["title"]?.text, title)
                    && LeafValue.matches(trigger.params["calendar"]?.text, calendar)
            },
            sentence: { t in
                let before = Int(t.params["minutesBefore"]?.number ?? 0)
                return (before > 0 ? "\(before) minutes before " : "When ") + "a calendar event starts"
            }),
    ]

    private static let byID: [String: TriggerKind] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    // MARK: Builders

    private static func simple(_ id: String, _ group: TriggerGroup, _ title: String, _ leaf: MetricID,
                               _ sentence: String, note: String? = nil,
                               _ condition: @escaping @Sendable (MetricValue?) -> Bool?) -> TriggerKind {
        TriggerKind(id: id, group: group, title: title, leaves: [leaf], params: [], mode: .predicate, note: note,
                    permission: nil, predicate: { _, values in .of(condition(values[leaf])) }, filter: nil,
                    sentence: { _ in sentence })
    }

    private static func threshold(_ id: String, _ group: TriggerGroup, _ title: String, _ leaf: MetricID,
                                  key: String, title paramTitle: String, range: ClosedRange<Double>,
                                  defaultValue: Double, below: Bool, unit: String) -> TriggerKind {
        TriggerKind(
            id: id, group: group, title: title, leaves: [leaf],
            params: [TriggerParamSpec(key, paramTitle, .number(range), default: .number(defaultValue), required: true)],
            mode: .predicate, note: nil, permission: nil,
            predicate: { trigger, values in
                let limit = trigger.params[key]?.number ?? defaultValue
                guard let v = LeafValue.number(values[leaf]) else { return .unknown }
                if below { return v < limit ? .on : (v >= limit + hysteresis ? .off : .band) }
                return v > limit ? .on : (v <= limit - hysteresis ? .off : .band)
            }, filter: nil,
            sentence: { "\(title) \($0.params[key]?.text ?? Scalar.number(defaultValue).text)\(unit)" })
    }

    private static func listTrigger(_ id: String, _ group: TriggerGroup, _ title: String, _ leaf: MetricID,
                                    mode: TriggerKind.Mode, paramKey: String, paramTitle: String,
                                    sentence: @escaping @Sendable (Trigger) -> String) -> TriggerKind {
        TriggerKind(id: id, group: group, title: title, leaves: [leaf],
                    params: [TriggerParamSpec(paramKey, paramTitle, .text)], mode: mode, note: nil, permission: nil,
                    predicate: nil, filter: { trigger, name in LeafValue.matches(trigger.params[paramKey]?.text, name) },
                    sentence: sentence)
    }

    // MARK: Value rules

    /// `power.source` is "Battery", "AC", "UPS" or "Unknown". Unknown is neither plugged nor unplugged.
    private static func isOnAdapter(_ value: MetricValue?) -> Bool? {
        guard let text = LeafValue.text(value) else { return nil }
        if text.lowercased().contains("unknown") { return nil }
        return isAC(text)
    }

    private static func isAC(_ text: String) -> Bool {
        let t = text.lowercased()
        return t == "ac" || t.hasPrefix("ac ") || t.contains("ac power") || t.contains("adapter")
    }

    private static func isAsleep(_ value: MetricValue?) -> Bool? {
        switch value {
        case .flag(let b): return b
        case .text(let s):
            let t = s.lowercased()
            if t.contains("sleep") && !t.contains("awake") { return true }
            if t.contains("awake") || t.contains("wake") || t.contains("active") { return false }
            return nil
        default: return nil
        }
    }

    private static func isLocked(_ value: MetricValue?) -> Bool? {
        if case .text(let s) = value {
            let t = s.lowercased()
            if t.contains("unlock") { return false }
            if t.contains("lock") { return true }
        }
        return LeafValue.flag(value)
    }
}

// MARK: - Schedules

enum Schedule {
    /// "2,3,4,5,6" to [2, 3, 4, 5, 6]; unreadable parts are dropped.
    static func weekdays(from text: String) -> [Int] {
        text.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }.filter { (1...7).contains($0) }.sorted()
    }

    static func weekdayNames(_ days: [Int]) -> String {
        let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        return days.map { names[$0 - 1] }.joined(separator: ", ")
    }

    /// "18:00" to (18, 0).
    static func hourMinute(_ text: String) -> (hour: Int, minute: Int)? {
        let parts = text.split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else { return nil }
        return (parts[0], parts[1])
    }

    /// The next time after `date` that is `time` on one of `days` (any day when empty).
    static func nextOccurrence(after date: Date, time: String, days: [Int], calendar: Calendar = .autoupdatingCurrent) -> Date? {
        guard let hm = hourMinute(time) else { return nil }
        for offset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: date),
                  let candidate = calendar.date(bySettingHour: hm.hour, minute: hm.minute, second: 0, of: day),
                  candidate > date else { continue }
            if days.isEmpty || days.contains(calendar.component(.weekday, from: candidate)) { return candidate }
        }
        return nil
    }
}
