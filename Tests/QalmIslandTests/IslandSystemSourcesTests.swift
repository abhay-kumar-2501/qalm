import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// The Island-hosted sources of 6.4: power, audio, brightness, privacy, Bluetooth, Focus.
@MainActor @Suite struct IslandSystemSourcesTests {
    let hub: FakeSensorHub
    let log = ActivityLog()
    let verbs = VerbRegistry()
    let sources: IslandSystemSources

    init() {
        hub = FakeSensorHub(catalog: islandDescriptors())
        sources = IslandSystemSources(environment: .init(hub: hub, activities: log.center, verbs: verbs,
                                                         appName: { $0 == "com.apple.VoiceMemos" ? "Voice Memos" : $0 }))
    }

    func install(_ kinds: Set<ActivityKind>) {
        sources.update(enabled: kinds, needsFocusState: false)
    }

    // MARK: Cost

    @Test func listenersUseEventAndPassiveDemandOnly() {
        install([.power, .audio, .brightness, .privacy, .bluetooth, .focus])
        #expect(!hub.activeSubscriptions.isEmpty)
        #expect(hub.activeSubscriptions.allSatisfy { $0.demand == .event || $0.demand == .passive })
        #expect(hub.load.timedTiers.isEmpty)
        let eventIDs = Set(hub.activeSubscriptions.filter { $0.demand == .event }.flatMap(\.ids))
        #expect(eventIDs.isSuperset(of: ["audio.output.volume", "audio.output.muted", "audio.output.device",
                                         "audio.input.inUse", "camera.inUse", "bluetooth.connectEvents",
                                         "power.source", "battery.isCharging", "display.brightnessEvents",
                                         "audio.input.muted"]))
        let passiveIDs = Set(hub.activeSubscriptions.filter { $0.demand == .passive }.flatMap(\.ids))
        #expect(passiveIDs.isSuperset(of: ["power.adapter.watts", "battery.percent", "audio.clients",
                                           "bluetooth.device.battery"]))
        sources.stop()
        #expect(hub.activeSubscriptions.isEmpty)
        #expect(sources.subscriptionCount == 0)
    }

    @Test func onlyEnabledKindsAreInstalled() {
        install([.audio])
        #expect(sources.installedKinds == [.audio])
        #expect(Set(hub.activeSubscriptions.flatMap(\.ids)).isDisjoint(with: ["power.source", "camera.inUse"]))
        install([])
        #expect(hub.activeSubscriptions.isEmpty)
    }

    @Test func focusIsAbsentWithoutTheLeaf() {
        install([.focus])
        #expect(!sources.focusAvailable)
        #expect(sources.installedKinds.isEmpty)
    }

    // MARK: Power

    @Test func plugShowsAdapterWattsAndUnplugShowsBattery() throws {
        install([.power])
        hub.publish("power.source", .text("Battery"))           // first reading: the current state
        #expect(log.posts("power.plug").isEmpty)
        hub.publish([MetricReading(id: "power.source", value: .text("AC")),
                     MetricReading(id: "power.adapter.watts", value: .number(67))])
        let plug = try #require(log.posts("power.plug").last)
        #expect(plug.readout == .text(HUDFormat.value(67, unit: .watts)))
        #expect(plug.lifetime == .transient(seconds: IslandConstants.plugSeconds))
        #expect(plug.glyph.symbol == "bolt.fill")
        hub.publish("power.source", .text("Battery"))
        #expect(log.posts("power.plug").last?.readout == .text("Battery"))
    }

    @Test func chargingIsOngoingBelowFullWithAProgressRing() throws {
        hub.publish("battery.isCharging", .flag(true))
        hub.publish("battery.percent", .number(82))
        install([.power])                                        // the state at install is posted
        let charging = try #require(log.posts("power.charging").last)
        #expect(charging.lifetime == .ongoing)
        #expect(charging.readout == .text(HUDFormat.value(82, unit: .percent)))
        #expect(charging.glyph.progress == 0.82)
        hub.publish("battery.percent", .number(100))
        #expect(log.ended.contains("power.charging"))
        #expect(log.posts("power.plug").isEmpty)                 // no plug transient without a change
    }

    @Test func criticalFiresWhenCrossingTenAndFiveOnBattery() throws {
        hub.publish("power.source", .text("Battery"))
        hub.publish("battery.percent", .number(12))
        install([.power])
        hub.publish("battery.percent", .number(11))
        #expect(log.posts("power.critical").isEmpty)
        hub.publish("battery.percent", .number(10))
        let critical = try #require(log.posts("power.critical").last)
        #expect(critical.urgency == .urgent)
        #expect(critical.lifetime == .transient(seconds: 8))
        hub.publish("battery.percent", .number(9))
        hub.publish("battery.percent", .number(5))
        #expect(log.posts("power.critical").count == 2)
        // On AC nothing fires.
        hub.publish("power.source", .text("AC"))
        hub.publish("battery.percent", .number(10))
        hub.publish("battery.percent", .number(4))
        #expect(log.posts("power.critical").count == 2)
    }

    @Test func ratioPercentagesAreScaled() {
        let ratio = FakeSensorHub.descriptor("battery.percent", unit: .ratio)
        #expect(SensorValues.percent(.number(0.82), unit: ratio.unit) == 82)
        #expect(SensorValues.percent(.number(82), unit: .percent) == 82)
        #expect(SensorValues.percent(.number(0.5), unit: nil) == 50)
        #expect(SensorValues.flag(.number(1)) == true)
        #expect(SensorValues.flag(.text("no")) == false)
        #expect(SensorValues.isExternalPower(.text("AC")) == true)
        #expect(SensorValues.isExternalPower(.text("Battery")) == false)
    }

    // MARK: Audio

    @Test func volumeChangeShowsALevelAndDeviceChangeShowsTheRoute() throws {
        hub.publish("audio.output.volume", .number(40))
        hub.publish("audio.output.device", .text("MacBook Air Speakers"))
        hub.publish("audio.output.muted", .flag(false))
        install([.audio])
        hub.publish("audio.output.volume", .number(40))          // unchanged: nothing
        #expect(log.posts("audio.volume").isEmpty)
        hub.publish("audio.output.volume", .number(62))
        let volume = try #require(log.posts("audio.volume").last)
        #expect(volume.readout == .level(0.62))
        #expect(volume.subtitle == "62%")                         // the exact value, as macOS writes it
        #expect(volume.glyph.symbol == "speaker.wave.2.fill")
        #expect(volume.lifetime == .transient(seconds: 1.5))      // 1.5 s after the last change
        #expect(IslandFace(volume).value == .text("62%"))
        #expect(IslandFace(volume).level == 0.62)
        hub.publish("audio.output.muted", .flag(true))
        let muted = try #require(log.posts("audio.volume").last)
        #expect(muted.readout == .level(0))
        #expect(muted.subtitle == "Muted")
        #expect(muted.glyph.symbol == "speaker.slash.fill")
        hub.publish([MetricReading(id: "audio.output.device", value: .text("AirPods Pro of Someone")),
                     MetricReading(id: "audio.output.transport", value: .text("Bluetooth")),
                     MetricReading(id: "audio.output.volume", value: .number(30))])
        let route = try #require(log.posts("audio.route").last)
        #expect(route.readout == .none)
        #expect(route.subtitle == "AirPods Pro of Someone")
        #expect(IslandFace(route).value == .text("AirPods Pro of Someone"))   // the name reads as the value
        #expect(route.glyph.symbol == "headphones")
        #expect(log.posts("audio.volume").count == 2)            // the new device's volume is not a change
    }

    @Test func heldVolumeKeysCoalesceIntoOneReadout() {
        hub.publish("audio.output.volume", .number(50))
        install([.audio])
        for v in stride(from: 56.25, through: 100, by: 6.25) { hub.publish("audio.output.volume", .number(v)) }
        let posts = log.posts("audio.volume")
        #expect(posts.count == 8)
        #expect(Set(posts.map(\.id)) == ["audio.volume"])        // one id: the arbiter updates it in place
        #expect(posts.last?.subtitle == "100%")
    }

    @Test func micMuteTogglesShowAReadout() throws {
        hub.publish("audio.input.muted", .flag(false))
        install([.audio])
        #expect(log.posts("audio.micMute").isEmpty)              // the current state is not a change
        hub.publish("audio.input.muted", .flag(true))
        let muted = try #require(log.posts("audio.micMute").last)
        #expect(muted.readout == .text("Muted"))
        #expect(muted.glyph.symbol == "mic.slash.fill")
        hub.publish("audio.input.muted", .flag(false))
        #expect(log.posts("audio.micMute").last?.readout == .text("On"))
    }

    // MARK: Brightness

    @Test func brightnessChangeShowsExactNitsAndALevelBar() throws {
        install([.brightness])
        #expect(hub.activeDemand(for: "display.brightnessEvents") == .event)   // listened to, never polled here
        hub.publish("display.brightnessEvents", .vector([242.36, 76.3]))     // first value: the current state
        #expect(log.posts("display.brightness").isEmpty)
        hub.publish("display.brightnessEvents", .vector([412.4, 87.5]))
        let brightness = try #require(log.posts("display.brightness").last)
        #expect(brightness.kind == .brightness)
        #expect(brightness.readout == .level(0.875))
        #expect(brightness.subtitle == "412 nits")
        #expect(brightness.glyph.symbol == "sun.max.fill")
        #expect(brightness.lifetime == .transient(seconds: 1.5))
        let face = IslandFace(brightness)
        #expect(face.value == .text("412 nits"))
        #expect(face.level == 0.875)
        #expect(face.subtitle == "88%")
        hub.publish("display.brightnessEvents", .vector([80, 25]))
        #expect(log.posts("display.brightness").last?.glyph.symbol == "sun.min.fill")
        #expect(log.posts("display.brightness").last?.subtitle == "80 nits")
    }

    @Test func brightnessSeededAtInstallIsNotEchoed() {
        hub.publish("display.brightnessEvents", .vector([300, 60]))
        install([.brightness])
        hub.publish("display.brightnessEvents", .vector([300, 60]))          // the same value again
        #expect(log.posts("display.brightness").isEmpty)
        hub.publish("display.brightnessEvents", .vector([250]))              // no slider: level from nits
        #expect(log.posts("display.brightness").last?.readout == .level(0.5))
        install([])
        #expect(hub.activeDemand(for: "display.brightnessEvents") == nil)    // switched off: the watch stops
    }

    // MARK: Privacy

    @Test func micInUseIsOngoingWithAStartTransientAndApps() throws {
        hub.publish("audio.input.inUse", .flag(false))
        install([.privacy])
        hub.publish([MetricReading(id: "audio.input.inUse", value: .flag(true)),
                     MetricReading(id: "audio.clients", value: .text("com.apple.VoiceMemos (in) · com.spotify.client (out)"))])
        let mic = try #require(log.posts("privacy.mic").last)
        #expect(mic.lifetime == .ongoing)
        #expect(mic.rows.first?.value == "Voice Memos")
        #expect(log.posts("privacy.mic.started").count == 1)
        #expect(mic.actions.isEmpty)                             // no mute verb registered
        hub.publish("audio.input.inUse", .flag(false))
        #expect(log.ended.contains("privacy.mic"))
    }

    @Test func micAlreadyInUseAtInstallHasNoStartTransient() {
        hub.publish("audio.input.inUse", .flag(true))
        hub.publish("camera.inUse", .number(1))
        install([.privacy])
        #expect(log.posts("privacy.mic").count == 1)
        #expect(log.posts("privacy.camera").count == 1)
        #expect(log.posts("privacy.mic.started").isEmpty)
        sources.stop()
        #expect(Set(log.ended).isSuperset(of: ["privacy.mic", "privacy.camera"]))
    }

    @Test func muteActionAppearsWhenTheVerbExists() throws {
        verbs.register(Verb(id: "control.setMicMute", title: "Mute", feature: .control,
                            parameters: [VerbParameter(name: "muted", title: "Muted", kind: .flag)], effect: .benign,
                            describe: { _ in "" }, run: { _, _ in .done(nil) }))
        hub.publish("audio.input.inUse", .flag(true))
        install([.privacy])
        let mic = try #require(log.posts("privacy.mic").last)
        #expect(mic.actions.map(\.id) == ["privacy.mic.mute"])
    }

    // MARK: Bluetooth

    @Test func bluetoothConnectShowsTheLowerBud() throws {
        install([.bluetooth])
        hub.publish("bluetooth.device.battery", .text("AirPods Pro: L 89% · R 93% · case 8%; Mouse: 50%"))
        hub.publish("bluetooth.connectEvents", .text("connected: AirPods Pro"))
        let connected = try #require(log.posts("bluetooth.connected").last)
        #expect(connected.readout == .text(HUDFormat.value(89, unit: .percent)))
        #expect(connected.title == "AirPods Pro")
        #expect(connected.rows.map(\.label) == ["Left", "Right", "Case"])
        hub.publish("bluetooth.connectEvents", .text("disconnected: AirPods Pro"))
        #expect(log.posts("bluetooth.connected").count == 1)
    }

    @Test func bluetoothEventHeldAtInstallIsNotReplayed() {
        hub.publish("bluetooth.connectEvents", .text("connected: Old"))
        install([.bluetooth])
        #expect(log.posts("bluetooth.connected").isEmpty)
        hub.publish("bluetooth.connectEvents", .text("connected: New"))
        #expect(log.posts("bluetooth.connected").map(\.title) == ["New"])
    }

    // MARK: Focus

    @Test func focusSourcePostsAndReportsQuietState() {
        let focusHub = FakeSensorHub(catalog: islandDescriptors(including: [FakeSensorHub.descriptor("system.focus")]))
        let focusLog = ActivityLog()
        let focus = IslandSystemSources(environment: .init(hub: focusHub, activities: focusLog.center, verbs: verbs,
                                                           appName: { $0 }))
        var states: [Bool] = []
        focus.onFocusChange = { states.append($0) }
        #expect(focus.focusAvailable)
        focus.update(enabled: [], needsFocusState: true)          // for quiet in Focus only: no activity
        focusHub.publish("system.focus", .text("Work"))
        #expect(states == [true])
        #expect(focusLog.posts("focus.active").isEmpty)
        focus.update(enabled: [.focus], needsFocusState: true)
        #expect(focusLog.posts("focus.active").last?.title == "Work")
        focusHub.publish("system.focus", .text("None"))
        #expect(states == [true, false])
        #expect(focusLog.ended.contains("focus.active"))
    }

    @Test func valueParsers() {
        #expect(SensorValues.bluetoothEvent(.text("connected: Magic Mouse")) == .connected("Magic Mouse"))
        #expect(SensorValues.bluetoothEvent(.text("Disconnected: X")) == .disconnected("X"))
        #expect(SensorValues.bluetoothBattery(.text("Mouse: 50%"), device: "mouse")?.summary == 50)
        #expect(SensorValues.bluetoothBattery(.text("None"), device: "Mouse") == nil)
        #expect(SensorValues.inputClients(.text("a.b (in, out) · c.d (out) · e.f (in)")) == ["a.b", "e.f"])
        #expect(SensorValues.inputClients(.text("None")).isEmpty)
        #expect(SensorValues.focus(.flag(true))?.active == true)
        #expect(SensorValues.focus(.text("Off"))?.active == false)
    }
}
