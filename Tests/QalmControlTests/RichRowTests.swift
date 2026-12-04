import Foundation
import QalmCore
import Testing
@testable import QalmControl

/// The optional presentation fields of Control's command rows (design spec 3.9, 5.2).
@MainActor struct RichRowTests {
    struct Slider {
        let value: Double
        let range: ClosedRange<Double>
        let step: Double
        let detents: [Double]
        let format: @Sendable (Double) -> String
        let set: @MainActor @Sendable (Double) -> Void
    }

    func slider(_ item: CommandItem) -> Slider? {
        guard case .slider(let value, let range, let step, let detents, let format, let set) = item.control else { return nil }
        return Slider(value: value, range: range, step: step, detents: detents, format: format, set: set)
    }

    func symbol(_ item: CommandItem) -> String? {
        if case .symbol(let name) = item.icon { return name }
        return nil
    }

    func facts(_ item: CommandItem) -> [CommandFact]? {
        if case .facts(_, _, let rows) = item.preview { return rows }
        return nil
    }

    // MARK: Audio

    @Test func volumeRowHasALevelAndASlider() async throws {
        let h = ControlHarness()
        let row = try #require(await rows(h.provider("control.audio"), "vol").first)
        #expect(row.title == "Volume: 50%")                        // unchanged
        #expect(row.score == ControlRanking.argumentScore)
        #expect(row.accessory == .level(0.5))
        let s = try #require(slider(row))
        #expect(s.value == 50)
        #expect(s.range == 0...100)
        #expect(s.step == 6.25)
        #expect(s.detents == [0, 50, 100])
        #expect(s.format(62) == "62%")
        s.set(30)
        #expect(h.feature.audio.outputVolumePercent == 30)
        #expect(h.audio.writes == ["volume.1.output=0.3"])
        // The detent rule the bar applies on ← →.
        #expect(CommandInlineControl.crossesDetent(from: 43.75, to: 50, detents: s.detents))
        #expect(CommandInlineControl.adjusted(s.value, by: 1, step: s.step, in: s.range) == 56.25)
    }

    @Test func fuzzyVolumeRowGetsTheSliderToo() async throws {
        let h = ControlHarness()
        let row = try #require(await rows(h.provider("control.audio"), "sound vol").first { $0.id == "control.audio:volume" })
        #expect(slider(row) != nil)
        #expect(await rows(h.provider("control.audio"), "volume 40").first?.control == nil)
    }

    @Test func muteAndMicRowsShowTheirState() async throws {
        let h = ControlHarness()
        let provider = h.provider("control.audio")
        #expect(try #require(await rows(provider, "mute").first).accessory == .toggle(false))
        _ = h.feature.audio.setOutputMuted(true)
        let unmute = try #require(await rows(provider, "mute").first)
        #expect(unmute.title == "Unmute output")
        #expect(unmute.accessory == .toggle(true))
        #expect(try #require(await rows(provider, "mic").first).accessory == .toggle(false))
        _ = h.feature.audio.setMicMuted(true)
        #expect(try #require(await rows(provider, "mic").first).accessory == .toggle(true))
    }

    @Test func chooseRowsCompleteAndShowTheCurrentDevice() async throws {
        let h = ControlHarness()
        h.hub.publish([MetricReading(id: "audio.output.transport", value: .text("Built-in"), date: Date()),
                       MetricReading(id: "audio.output.sampleRate", value: .number(48), date: Date()),
                       MetricReading(id: "audio.output.channels", value: .number(2), date: Date())])
        let items = await rows(h.provider("control.audio"), "outp")
        let output = try #require(items.first { $0.id == "control.audio:choose.output" })
        #expect(output.title == "Choose audio output")
        #expect(output.completion == "output ")
        #expect(output.accessory == .text("MacBook Air Speakers"))
        #expect(facts(output) == [CommandFact("Name", "MacBook Air Speakers"), CommandFact("Kind", "Output"),
                                  CommandFact("Connection", "Built-in"), CommandFact("Sample rate", "48 kHz"),
                                  CommandFact("Channels", "2"), CommandFact("Volume", "50%"), CommandFact("Muted", "No")])
        let input = try #require(await rows(h.provider("control.audio"), "inpu").first { $0.id == "control.audio:choose.input" })
        #expect(input.completion == "input ")
        #expect(input.accessory == .text("AirPods Pro"))
        // The hotkey prefills what Tab completes to.
        h.feature.start()
        h.hotkeys.fire("control.audioOutput")
        #expect(h.host.prefills.last == output.completion)
    }

    @Test func deviceRowsGetSymbolsAndACheckmark() async throws {
        let h = ControlHarness()
        h.hub.publish("audio.output.transport", .text("USB"))
        let items = await rows(h.provider("control.audio"), "output")
        #expect(items.map(\.title) == ["MacBook Air Speakers", "AirPods Pro"])     // unchanged
        #expect(items.map(\.accessory) == [.checkmark, nil])
        #expect(items.map(symbol) == ["cable.connector", "airpodspro"])       // transport of the current device
        #expect(facts(items[1]) == [CommandFact("Name", "AirPods Pro"), CommandFact("Kind", "Output and Input"),
                                    CommandFact("State", "Not in use")])
        let inputs = await rows(h.provider("control.audio"), "input")
        #expect(inputs.map(symbol) == ["airpodspro", "cable.connector"])
        #expect(inputs.first?.accessory == .checkmark)
    }

    // MARK: Keep awake

    @Test func keepAwakeRowHasStateChoicesAndFacts() async throws {
        let h = ControlHarness()
        let provider = h.provider("control.awake")
        let row = try #require(await rows(provider, "awake").first)
        #expect(row.title == "Keep awake until turned off")          // unchanged
        #expect(row.accessory == .toggle(false))
        guard case .choices(let options, let selected, let pick) = row.control else {
            Issue.record("no choices")
            return
        }
        #expect(options == ["15 min", "1 h", "Until off"])
        #expect(selected == nil)
        #expect(facts(row) == [CommandFact("Keep awake", "Off"), CommandFact("Screen", "Stays on"),
                               CommandFact("Stops on battery at", "15%")])
        pick(1)
        #expect(h.feature.keepAwake.state == .on(display: true, until: h.clock.now.addingTimeInterval(3600)))
        #expect(h.assertions.acquireCount == 1)

        let held = try #require(await rows(provider, "awake").first)
        #expect(held.title == "Turn off keep awake")
        #expect(held.subtitle?.hasSuffix("· 1 h left") == true)
        #expect(held.accessory == .countdown(h.clock.now.addingTimeInterval(3600)))
        #expect(facts(held)?.contains(CommandFact("Time left", "1 h left")) == true)
        pick(2)
        #expect(h.feature.keepAwake.state == .on(display: true, until: nil))
        let open = try #require(await rows(provider, "caffeinate").first)
        #expect(open.accessory == .toggle(true))
        if case .choices(_, let selected, _) = open.control { #expect(selected == 2) } else { Issue.record("no choices") }
        // Rows with explicit arguments stay plain.
        #expect(await rows(provider, "awake 1h").first?.control == nil)
    }

    // MARK: Dim

    @Test func dimRowHasALevelASliderAndScreens() async throws {
        let h = ControlHarness()
        _ = h.feature.dimming.set(20, on: h.gamma.displayList[1])
        let row = try #require(await rows(h.provider("control.dim"), "dim").first)
        #expect(row.title == "Dim screen")                         // unchanged
        #expect(row.accessory == .level(0))                       // pointer display (built-in) is not dimmed
        let s = try #require(slider(row))
        #expect(s.step == Double(DimmingFeature.step))
        #expect(s.range == 0...100)
        #expect(s.format(0) == "Off")
        #expect(s.format(40) == "40%")
        s.set(40)
        #expect(h.feature.dimming.level(of: 1) == 40)
        s.set(100)
        #expect(h.gamma.factors[1] == DimmingFeature.floor)        // 100 is the 0.15 gamma floor
        guard case .screens(let specs, let caption) = row.preview else {
            Issue.record("no screens")
            return
        }
        #expect(specs.map(\.name) == ["Built-in Display", "LG UltraFine"])
        #expect(specs.map(\.dim) == [0, MiniScreenSpec.dimOpacity(percent: 20)])
        #expect(caption.last == "Lowers contrast; saves no power.")
    }

    // MARK: System and panel

    @Test func darkModeRowShowsTheAppearance() async throws {
        let h = ControlHarness()
        let provider = h.provider("control.system")
        let row = try #require(await rows(provider, "dark").first { $0.id == "control.system:toggleDarkMode" })
        #expect(row.title == "Toggle Dark Mode")
        #expect(row.accessory == .toggle(false))
        h.dark.value = true
        #expect(try #require(await rows(provider, "dark").first { $0.id == "control.system:toggleDarkMode" }).accessory == .toggle(true))
        #expect(try #require(await rows(provider, "lock").first).accessory == nil)
    }
}
