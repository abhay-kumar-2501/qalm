import Foundation
import QalmCore
import Testing
@testable import QalmAutomations

/// Each trigger of spec 10B.2 fires once on its edge, and a condition already true when the
/// evaluator is primed fires nothing.
@MainActor @Suite struct TriggerTests {
    typealias Step = (MetricID, MetricValue)

    struct Case {
        var name: String
        var trigger: Trigger
        var prime: [Step]
        var steps: [Step]
        /// One signal per step.
        var expected: [TriggerSignal]
    }

    private static let date = Date(timeIntervalSince1970: 1_800_000_000)

    /// Primes an evaluator, then feeds each step as a reading and collects the signals.
    func run(_ trigger: Trigger, prime: [Step], steps: [Step]) -> [TriggerSignal] {
        guard let evaluator = TriggerEvaluator(trigger: trigger) else { return [] }
        var values: LeafValues = [:]
        var readings: [MetricID: MetricReading] = [:]
        for (id, value) in prime {
            values[id] = value
            readings[id] = MetricReading(id: id, value: value, date: Self.date)
        }
        evaluator.prime(values: values, readings: readings)
        var signals: [TriggerSignal] = []
        for (n, (id, value)) in steps.enumerated() {
            values[id] = value
            let reading = MetricReading(id: id, value: value, date: Self.date.addingTimeInterval(Double(n + 1)))
            signals.append(evaluator.process(reading, values: values))
        }
        return signals
    }

    @Test func everyPredicateAndListTriggerFiresOnceOnItsEdge() {
        let cases: [Case] = [
            Case(name: "plugged in", trigger: Trigger(type: "power.pluggedIn"),
                 prime: [("power.source", .text("battery"))], steps: [("power.source", .text("ac")), ("power.source", .text("ac"))],
                 expected: [.fire("ac"), .none]),
            Case(name: "unplugged", trigger: Trigger(type: "power.unplugged"),
                 prime: [("power.source", .text("ac"))], steps: [("power.source", .text("battery"))], expected: [.fire("battery")]),
            Case(name: "charger below 30 W", trigger: Trigger(type: "charger.below", params: ["watts": .number(30)]),
                 prime: [("power.adapter.watts", .number(60))], steps: [("power.adapter.watts", .number(20)), ("power.adapter.watts", .number(10))],
                 expected: [.fire("20"), .none]),
            Case(name: "thermal reaches serious", trigger: Trigger(type: "thermal.reaches", params: ["level": .string("serious")]),
                 prime: [("thermal.state", .text("nominal"))],
                 steps: [("thermal.state", .text("fair")), ("thermal.state", .text("serious")), ("thermal.state", .text("critical")),
                         ("thermal.state", .text("nominal"))],
                 expected: [.none, .fire("serious"), .none, .fell]),
            Case(name: "external display connected", trigger: Trigger(type: "display.externalConnected"),
                 prime: [("display.external.list", .text(""))], steps: [("display.external.list", .text("LG UltraFine"))],
                 expected: [.fire("LG UltraFine")]),
            Case(name: "external display disconnected", trigger: Trigger(type: "display.externalDisconnected"),
                 prime: [("display.external.list", .text("LG UltraFine"))], steps: [("display.external.list", .text(""))],
                 expected: [.fire("")]),
            Case(name: "lid closed", trigger: Trigger(type: "lid.closed"),
                 prime: [("lid.closed", .flag(false))], steps: [("lid.closed", .flag(true))], expected: [.fire("true")]),
            Case(name: "lid opened", trigger: Trigger(type: "lid.opened"),
                 prime: [("lid.closed", .flag(true))], steps: [("lid.closed", .flag(false))], expected: [.fire("false")]),
            Case(name: "named output device connected", trigger: Trigger(type: "audio.outputConnected", params: ["name": .string("AirPods")]),
                 prime: [("audio.devices", .text("Speakers"))],
                 steps: [("audio.devices", .text("Speakers\nUSB Mic")), ("audio.devices", .text("Speakers\nUSB Mic\nAirPods Pro")),
                         ("audio.devices", .text("Speakers\nUSB Mic\nAirPods Pro"))],
                 expected: [.none, .fire("AirPods Pro"), .none]),
            Case(name: "any output device connected", trigger: Trigger(type: "audio.outputConnected"),
                 prime: [("audio.devices", .text("Speakers"))], steps: [("audio.devices", .text("Speakers\nUSB Mic"))],
                 expected: [.fire("USB Mic")]),
            Case(name: "microphone starts", trigger: Trigger(type: "mic.started"),
                 prime: [("audio.input.inUse", .flag(false))], steps: [("audio.input.inUse", .flag(true))], expected: [.fire("true")]),
            Case(name: "microphone stops", trigger: Trigger(type: "mic.stopped"),
                 prime: [("audio.input.inUse", .flag(true))], steps: [("audio.input.inUse", .flag(false))], expected: [.fire("false")]),
            Case(name: "joined Wi-Fi", trigger: Trigger(type: "wifi.joined", params: ["ssid": .string("Home")]),
                 prime: [("wifi.ssid", .text("Cafe"))], steps: [("wifi.ssid", .text("Home"))], expected: [.fire("Home")]),
            Case(name: "left Wi-Fi", trigger: Trigger(type: "wifi.left", params: ["ssid": .string("Home")]),
                 prime: [("wifi.ssid", .text("Home"))], steps: [("wifi.ssid", .text("Cafe"))], expected: [.fire("Cafe")]),
            Case(name: "VPN up", trigger: Trigger(type: "vpn.up"),
                 prime: [("network.vpn", .flag(false))], steps: [("network.vpn", .flag(true))], expected: [.fire("true")]),
            Case(name: "VPN down", trigger: Trigger(type: "vpn.down"),
                 prime: [("network.vpn", .flag(true))], steps: [("network.vpn", .flag(false))], expected: [.fire("false")]),
            Case(name: "sleep", trigger: Trigger(type: "system.sleep"),
                 prime: [("system.sleepState", .text("awake"))], steps: [("system.sleepState", .text("asleep"))], expected: [.fire("asleep")]),
            Case(name: "wake", trigger: Trigger(type: "system.wake"),
                 prime: [("system.sleepState", .text("asleep"))], steps: [("system.sleepState", .text("awake"))], expected: [.fire("awake")]),
            Case(name: "locked", trigger: Trigger(type: "system.locked"),
                 prime: [("system.sessionLocked", .flag(false))], steps: [("system.sessionLocked", .flag(true))], expected: [.fire("true")]),
            Case(name: "unlocked", trigger: Trigger(type: "system.unlocked"),
                 prime: [("system.sessionLocked", .flag(true))], steps: [("system.sessionLocked", .flag(false))], expected: [.fire("false")]),
            Case(name: "app launched", trigger: Trigger(type: "app.launched", params: ["app": .string("Xcode")]),
                 prime: [("system.runningApps", .text("Finder\nSafari"))],
                 steps: [("system.runningApps", .text("Finder\nSafari\nMail")), ("system.runningApps", .text("Finder\nSafari\nMail\nXcode"))],
                 expected: [.none, .fire("Xcode")]),
            Case(name: "app quit", trigger: Trigger(type: "app.quit", params: ["app": .string("Safari")]),
                 prime: [("system.runningApps", .text("Finder\nSafari"))], steps: [("system.runningApps", .text("Finder"))],
                 expected: [.fire("Safari")]),
            Case(name: "app frontmost", trigger: Trigger(type: "app.frontmost", params: ["app": .string("Xcode")]),
                 prime: [("system.frontmostApp", .text("Finder"))],
                 steps: [("system.frontmostApp", .text("Xcode")), ("system.frontmostApp", .text("Xcode")), ("system.frontmostApp", .text("Finder"))],
                 expected: [.fire("Xcode"), .none, .fell]),
            Case(name: "volume mounted", trigger: Trigger(type: "storage.mounted"),
                 prime: [("storage.volumes", .text("Macintosh HD"))], steps: [("storage.volumes", .text("Macintosh HD\nBackup"))],
                 expected: [.fire("Backup")]),
            Case(name: "volume unmounted", trigger: Trigger(type: "storage.unmounted"),
                 prime: [("storage.volumes", .text("Macintosh HD\nBackup"))], steps: [("storage.volumes", .text("Macintosh HD"))],
                 expected: [.fire("Backup")]),
            Case(name: "free space below 20 GB", trigger: Trigger(type: "storage.freeBelow", params: ["gb": .number(20)]),
                 prime: [("storage.available", .number(100e9))],
                 steps: [("storage.available", .number(19e9)), ("storage.available", .number(21e9)), ("storage.available", .number(19e9)),
                         ("storage.available", .number(22e9)), ("storage.available", .number(19e9))],
                 expected: [.fire("19000000000"), .none, .none, .fell, .fire("19000000000")]),
        ]
        for c in cases {
            #expect(run(c.trigger, prime: c.prime, steps: c.steps) == c.expected, Comment(rawValue: c.name))
        }
    }

    @Test func airPodsConnectionEventsFireForEachNewReading() {
        let trigger = Trigger(type: "audio.airpodsConnected")
        let signals = run(trigger, prime: [], steps: [
            ("bluetooth.connectEvents", .text("Beats Flex connected")),
            ("bluetooth.connectEvents", .text("Sam's AirPods Pro connected")),
            ("bluetooth.connectEvents", .text("Sam's AirPods Pro disconnected")),
            ("bluetooth.connectEvents", .text("Sam's AirPods Pro connected")),
        ])
        #expect(signals == [.none, .fire("Sam's AirPods Pro connected"), .none, .fire("Sam's AirPods Pro connected")])
    }

    /// The strings the real probes in `QalmSensors` emit (`SENSORS` probes: PowerSourcesProbe, ThermalStateProbes,
    /// DisplayFormat, AudioProbe, SystemAppsProbe, StorageVolumesProbe, BluetoothConnectProbe,
    /// SystemSleepSessionProbe), not the shapes the engine was first written against.
    @Test func triggersReadTheProbesRealValueFormats() {
        let cases: [Case] = [
            Case(name: "AC after Battery", trigger: Trigger(type: "power.pluggedIn"),
                 prime: [("power.source", .text("Battery"))], steps: [("power.source", .text("AC"))], expected: [.fire("AC")]),
            Case(name: "Battery after AC", trigger: Trigger(type: "power.unplugged"),
                 prime: [("power.source", .text("AC"))], steps: [("power.source", .text("Battery"))], expected: [.fire("Battery")]),
            Case(name: "Unknown is not unplugged", trigger: Trigger(type: "power.unplugged"),
                 prime: [("power.source", .text("AC"))], steps: [("power.source", .text("Unknown"))], expected: [.none]),
            Case(name: "thermal Serious", trigger: Trigger(type: "thermal.reaches", params: ["level": .string("serious")]),
                 prime: [("thermal.state", .text("Nominal"))], steps: [("thermal.state", .text("Fair")), ("thermal.state", .text("Serious"))],
                 expected: [.none, .fire("Serious")]),
            Case(name: "display none then one", trigger: Trigger(type: "display.externalConnected"),
                 prime: [("display.external.list", .text("None connected"))],
                 steps: [("display.external.list", .text("1 · LG UltraFine 3840 × 2160 @ 60 Hz"))],
                 expected: [.fire("1 · LG UltraFine 3840 × 2160 @ 60 Hz")]),
            Case(name: "display one then none", trigger: Trigger(type: "display.externalDisconnected"),
                 prime: [("display.external.list", .text("2 · A 1920 × 1080; B 2560 × 1440 (looks like 1280 × 720) @ 60 Hz"))],
                 steps: [("display.external.list", .text("None connected"))], expected: [.fire("None connected")]),
            Case(name: "audio devices comma-joined", trigger: Trigger(type: "audio.outputConnected", params: ["name": .string("AirPods")]),
                 prime: [("audio.devices", .text("MacBook Pro Speakers, MacBook Pro Microphone"))],
                 steps: [("audio.devices", .text("MacBook Pro Speakers, MacBook Pro Microphone, Sam's AirPods Pro"))],
                 expected: [.fire("Sam's AirPods Pro")]),
            Case(name: "app launched in the count-prefixed list", trigger: Trigger(type: "app.launched", params: ["app": .string("Xcode")]),
                 prime: [("system.runningApps", .text("2 apps: Finder, Safari"))],
                 steps: [("system.runningApps", .text("3 apps: Finder, Safari, Xcode"))], expected: [.fire("Xcode")]),
            Case(name: "a changed count alone is not a launch", trigger: Trigger(type: "app.launched"),
                 prime: [("system.runningApps", .text("2 apps: Finder, Safari"))],
                 steps: [("system.runningApps", .text("2 apps: Finder, Safari")), ("system.runningApps", .text("1 app: Finder"))],
                 expected: [.none, .none]),
            Case(name: "app quit", trigger: Trigger(type: "app.quit", params: ["app": .string("Safari")]),
                 prime: [("system.runningApps", .text("2 apps: Finder, Safari"))],
                 steps: [("system.runningApps", .text("1 app: Finder"))], expected: [.fire("Safari")]),
            Case(name: "the +N more tail is not an app", trigger: Trigger(type: "app.launched"),
                 prime: [("system.runningApps", .text("27 apps: A, B, +2 more"))],
                 steps: [("system.runningApps", .text("28 apps: A, B, +3 more"))], expected: [.none]),
            Case(name: "volume mounted", trigger: Trigger(type: "storage.mounted"),
                 prime: [("storage.volumes", .text("Macintosh HD (245 GB)"))],
                 steps: [("storage.volumes", .text("Macintosh HD (245 GB) · Backup (1 TB)"))], expected: [.fire("Backup")]),
            Case(name: "volume unmounted", trigger: Trigger(type: "storage.unmounted", params: ["name": .string("Backup")]),
                 prime: [("storage.volumes", .text("Macintosh HD (245 GB) · Backup (1 TB)"))],
                 steps: [("storage.volumes", .text("Macintosh HD (245 GB)"))], expected: [.fire("Backup")]),
            Case(name: "sleep", trigger: Trigger(type: "system.sleep"),
                 prime: [("system.sleepState", .text("Awake"))], steps: [("system.sleepState", .text("Asleep"))], expected: [.fire("Asleep")]),
            Case(name: "display off is neither asleep nor awake", trigger: Trigger(type: "system.sleep"),
                 prime: [("system.sleepState", .text("Awake"))], steps: [("system.sleepState", .text("Display off"))], expected: [.none]),
            Case(name: "wake", trigger: Trigger(type: "system.wake"),
                 prime: [("system.sleepState", .text("Asleep"))], steps: [("system.sleepState", .text("Awake"))], expected: [.fire("Awake")]),
            Case(name: "AirPods connect event", trigger: Trigger(type: "audio.airpodsConnected"),
                 prime: [], steps: [("bluetooth.connectEvents", .text("connected: Beats Flex")),
                                    ("bluetooth.connectEvents", .text("connected: Sam's AirPods Pro")),
                                    ("bluetooth.connectEvents", .text("disconnected: Sam's AirPods Pro"))],
                 expected: [.none, .fire("connected: Sam's AirPods Pro"), .none]),
        ]
        for c in cases {
            #expect(run(c.trigger, prime: c.prime, steps: c.steps) == c.expected, Comment(rawValue: c.name))
        }
    }

    @Test func calendarValueIsEpochTitleCalendar() throws {
        let event = try #require(AutomationEngine.parseEvent(.text("1796124000\tStandup\tWork")))
        #expect(event.start == Date(timeIntervalSince1970: 1_796_124_000) && event.title == "Standup")
        #expect(AutomationEngine.parseEvent(.text("No events in the next 7 days")) == nil)
    }

    @Test func anEventAlreadyInTheHubAtPrimeTimeDoesNotFire() throws {
        let trigger = Trigger(type: "audio.airpodsConnected")
        let evaluator = try #require(TriggerEvaluator(trigger: trigger))
        let old = MetricReading(id: "bluetooth.connectEvents", value: .text("AirPods connected"), date: Self.date)
        evaluator.prime(values: ["bluetooth.connectEvents": old.value], readings: ["bluetooth.connectEvents": old])
        #expect(evaluator.process(old, values: ["bluetooth.connectEvents": old.value]) == .none)
    }

    // MARK: Edges, hysteresis and priming

    @Test func aConditionAlreadyTrueAtPrimeDoesNotFire() {
        let trigger = Trigger(type: "battery.below", params: ["percent": .number(20)])
        let signals = run(trigger, prime: [("battery.percent", .number(10))], steps: [("battery.percent", .number(9)), ("battery.percent", .number(8))])
        #expect(signals == [.none, .none])
    }

    @Test func thresholdsHaveHysteresis() {
        let trigger = Trigger(type: "battery.below", params: ["percent": .number(20)])
        let signals = run(trigger, prime: [("battery.percent", .number(50))], steps: [
            ("battery.percent", .number(19)),   // fires
            ("battery.percent", .number(21)),   // inside the band: still latched
            ("battery.percent", .number(19)),   // no second fire
            ("battery.percent", .number(22)),   // re-arms at 22
            ("battery.percent", .number(19)),   // fires again
        ])
        #expect(signals == [.fire("19"), .none, .none, .fell, .fire("19")])
    }

    @Test func batteryAboveHasHysteresisToo() {
        let trigger = Trigger(type: "battery.above", params: ["percent": .number(80)])
        let signals = run(trigger, prime: [("battery.percent", .number(50))], steps: [
            ("battery.percent", .number(81)), ("battery.percent", .number(79)), ("battery.percent", .number(81)),
            ("battery.percent", .number(78)), ("battery.percent", .number(81)),
        ])
        #expect(signals == [.fire("81"), .none, .none, .fell, .fire("81")])
    }

    @Test func aLeafWithNoValueAtPrimeIsPrimedSilentlyByItsFirstReading() {
        let trigger = Trigger(type: "battery.below", params: ["percent": .number(20)])
        let signals = run(trigger, prime: [], steps: [
            ("battery.percent", .number(10)), ("battery.percent", .number(30)), ("battery.percent", .number(10)),
        ])
        #expect(signals == [.none, .fell, .fire("10")])
    }

    @Test func aListLeafWithNoValueAtPrimeDoesNotFireForItsFirstReading() {
        let trigger = Trigger(type: "audio.outputConnected")
        let signals = run(trigger, prime: [], steps: [("audio.devices", .text("Speakers")), ("audio.devices", .text("Speakers\nUSB"))])
        #expect(signals == [.none, .fire("USB")])
    }

    @Test func readingsOfOtherLeavesAreIgnored() {
        let trigger = Trigger(type: "battery.below", params: ["percent": .number(20)])
        #expect(run(trigger, prime: [("battery.percent", .number(50))], steps: [("lid.closed", .flag(true))]) == [.none])
    }

    // MARK: Catalogue

    @Test func theCatalogueCoversSpecTriggersAndEveryLeafIsInTheTaxonomy() {
        #expect(TriggerCatalog.all.count == 32)
        #expect(Set(TriggerCatalog.all.map(\.id)).count == TriggerCatalog.all.count)
        for kind in TriggerCatalog.all {
            for leaf in kind.leaves { #expect(MetricTaxonomy.contains(leaf), Comment(rawValue: "\(kind.id) -> \(leaf)")) }
            #expect(!kind.words(for: Trigger(type: kind.id)).isEmpty)
        }
    }

    @Test func scheduleFindsTheNextWeekdayOccurrence() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let saturday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 19)))
        let next = try #require(Schedule.nextOccurrence(after: saturday, time: "18:00", days: [2, 3, 4, 5, 6], calendar: calendar))
        #expect(calendar.component(.weekday, from: next) == 2)      // Monday
        #expect(calendar.component(.hour, from: next) == 18)
        #expect(Schedule.nextOccurrence(after: saturday, time: "25:00", days: [], calendar: calendar) == nil)
    }
}
