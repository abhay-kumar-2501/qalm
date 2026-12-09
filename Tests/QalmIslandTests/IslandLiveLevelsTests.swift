import AppKit
import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// Volume and brightness live in the Island on every key press (PR 1b): every change the hub
/// delivers is one readout update, in order, the last value always shown; mute, device switches
/// and idle cost; and the wing face (glyph left, rounded teal value with its bar right, the same
/// symmetric wings as every live activity).
@MainActor @Suite struct IslandLiveLevelsTests {
    let scheduler = ManualScheduler()
    let hub = FakeSensorHub(catalog: islandDescriptors())
    let log: ActivityLog
    let sources: IslandSystemSources

    init() {
        log = ActivityLog(scheduler: scheduler)
        sources = IslandSystemSources(environment: .init(hub: hub, activities: log.center, verbs: VerbRegistry(),
                                                         appName: { $0 }, scheduler: scheduler))
        hub.publish([MetricReading(id: "audio.output.volume", value: .number(50)),
                     MetricReading(id: "audio.output.muted", value: .flag(false)),
                     MetricReading(id: "audio.output.device", value: .text("MacBook Air Speakers")),
                     MetricReading(id: "audio.output.transport", value: .text("Built-in")),
                     MetricReading(id: "display.brightnessEvents", value: .vector([190, 65, 0]))])
        sources.update(enabled: [.audio, .brightness], needsFocusState: false)
    }

    private var volumes: [String] { log.posts("audio.volume").compactMap(\.subtitle) }

    @Test func rapidChangesAreEachShownInOrderWithTheLastValueLast() {
        // A held key with ⇧⌥ quarter steps mixed in: every change is one update, none dropped.
        let steps = [51.5625, 53.125, 59.375, 65.625, 71.875, 73.4375, 79.6875, 85.9375]
        for value in steps { hub.publish("audio.output.volume", .number(value)) }
        #expect(volumes == steps.map { IslandFace.percent($0 / 100) })
        #expect(log.posts("audio.volume").last?.readout == .level(0.859375))
    }

    @Test func theSameValueAgainIsNoUpdate() {
        hub.publish("audio.output.volume", .number(56.25))
        hub.publish("audio.output.volume", .number(56.25))   // a second listener firing for one press
        #expect(volumes == ["56%"])
    }

    @Test func muteAndUnmute() {
        hub.publish("audio.output.muted", .flag(true))
        hub.publish("audio.output.muted", .flag(false))
        let posts = log.posts("audio.volume")
        #expect(posts.map(\.subtitle) == ["Muted", "50%"])
        #expect(posts.first?.glyph.symbol == "speaker.slash.fill")
        #expect(posts.first?.readout == .level(0))
    }

    @Test func aDeviceSwitchMidChangeShowsTheRouteThenTheNewDevicesLevels() {
        hub.publish("audio.output.volume", .number(56.25))
        hub.publish([MetricReading(id: "audio.output.device", value: .text("Abhay's AirPods Pro")),
                     MetricReading(id: "audio.output.transport", value: .text("Bluetooth")),
                     MetricReading(id: "audio.output.volume", value: .number(30))])
        #expect(log.posts("audio.route").last?.subtitle == "Abhay's AirPods Pro")
        #expect(volumes == ["56%"])   // the new device's own level arriving with it is not a change
        hub.publish("audio.output.volume", .number(36.25))
        let post = log.posts("audio.volume").last
        #expect(post?.subtitle == "36%")
        #expect(post?.rows.first?.label == IslandFace.outputRowLabel)
        let face = IslandFace(post!).compactForWings()
        #expect(face.levelDevice == "Abhay's AirPods Pro")
        // After the glyph, without the owner: the whole name when it fits a live wing, else its
        // first word ("AirPods Pro" is a few points too wide at 11 pt beside the glyph).
        #expect(["AirPods Pro", "AirPods"].contains(face.wingDevice))
        #expect(face.value == .text("36%"))          // the level and its bar stay on the right
        #expect(face.level == 0.3625)
        let content = IslandText.wingContent(face)
        #expect(content.left > IslandSymbolView.width(battery: false))
        #expect(content.left + 2 * IslandConstants.wingPadding <= IslandPlanner.liveWingRange.upperBound)
    }

    @Test func theBuiltInOutputIsNeverNamedInTheWing() {
        hub.publish("audio.output.volume", .number(62.5))
        let post = log.posts("audio.volume").last
        #expect(post?.rows.first?.label == "Device")
        let face = IslandFace(post!).compactForWings()
        #expect(face.value == .text("63%"))
        #expect(face.wingDevice == nil)
    }

    @Test func aLongDeviceNameFallsBackToTheLevelAlone() {
        var face = IslandFace(symbol: "speaker.wave.2.fill", tone: .plain, value: .text("62%"), level: 0.62, title: "Volume")
        face.levelDevice = "Supercalifragilisticexpialidocious-Speakers Pro"
        let wing = face.compactForWings()
        #expect(wing.wingDevice == nil)
        #expect(wing.value == .text("62%"))
    }

    @Test func brightnessStepsAreEachShownWithTheirNits() {
        let steps: [[Double]] = [[215, 71.25, 0], [240, 77.5, 0], [268, 83.75, 0], [281, 84.1, 0]]
        for step in steps { hub.publish("display.brightnessEvents", .vector(step)) }
        let posts = log.posts("display.brightness")
        #expect(posts.compactMap(\.subtitle) == ["215 nits", "240 nits", "268 nits", "281 nits"])
        #expect(posts.last?.rows.first?.value == "84%")
    }

    @Test func idleHoldsOnlyEventSubscriptionsAndNoTimers() {
        #expect(scheduler.pending == 0)
        #expect(hub.activeSubscriptions.allSatisfy { $0.demand == .event || $0.demand == .passive })
        #expect(sources.pendingOneShots == 0)
    }

    // MARK: The wing face

    @Test func aLevelIsDrawnInTheRightWingNotAStripUnderTheNotch() {
        let face = IslandFace(symbol: "sun.max.fill", tone: .plain, value: .text("≈ 312 nits"), level: 0.6, title: "Brightness")
        let wing = face.compactForWings()
        #expect(wing.value == .text("≈ 312 nits"))   // a level is never cut to a few characters
        let content = IslandText.wingContent(wing)
        #expect(!content.bar)
        #expect(content.leading == .glyph && content.trailing == .value)
        // Room for the widest level from the start: three digits, so a held key never grows the wing.
        let narrow = IslandText.wingContent(IslandFace(symbol: "sun.max.fill", tone: .plain, value: .text("≈ 85 nits"),
                                                       level: 0.2, title: "Brightness"))
        #expect(narrow.right == content.right)
        #expect(content.right + 2 * IslandConstants.wingPadding <= IslandPlanner.liveWingRange.upperBound)
    }

    @Test func muteAndAnEstimateNeverResizeTheWings() {
        func right(_ text: String) -> CGFloat {
            IslandText.wingContent(IslandFace(symbol: "s", tone: .plain, value: .text(text), level: 0.5, title: "V")).right
        }
        #expect(right("62%") == right("Muted"))
        #expect(right("6%") == right("100%"))
        #expect(right("312 nits") == right("≈ 312 nits"))
    }

    @Test func levelTemplatePadsTheFirstNumberToThreeDigits() {
        #expect(IslandText.levelTemplate("62% AirPods") == "000% AirPods")
        #expect(IslandText.levelTemplate("≈ 85 nits") == "≈ 000 nits")
        #expect(IslandText.levelTemplate("Muted") == "Muted")
        #expect(IslandText.levelTemplate("1000 nits") == "0000 nits")
    }

    @Test func theLevelsFaceIsRoundedWithMonospacedDigits() {
        let font = IslandText.levelFont()
        #expect(font.fontName != NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold).fontName
            || font.fontDescriptor.fontAttributes.description.lowercased().contains("rounded"))
        #expect(IslandText.width("11%", rounded: true) == IslandText.width("88%", rounded: true))
        #expect(IslandText.width("100%", rounded: true) > 0)
    }

    @Test func atDefaultsAVolumeKeyIsShownInTheIslandInSymmetricWings() throws {
        let h = IslandHarness()
        h.system.addStatusItem(x: 1001)
        h.system.menuEdge = IslandMenuEdge(maxX: 300, cgY: 0)
        let controller = h.makeController()
        controller.start()
        h.hub.publish("audio.output.volume", .number(50))
        h.hub.publish("audio.output.volume", .number(56.25))
        #expect(controller.content.presentation.primary?.id == "audio.volume")
        let surface = h.surfaces.live[0]
        guard case .wings(let wings) = surface.display.mode else {
            Issue.record("expected wings, got \(surface.display.mode)")
            return
        }
        #expect(wings.strip == 0)
        #expect(wings.layout == .split)
        let notch = try #require(surface.display.geometry.notch)
        let rect = surface.display.geometry.rect(for: surface.display.mode)
        #expect(notch.minX - rect.minX == rect.maxX - notch.maxX)
        // Settles 1.5 s after the last press.
        h.scheduler.advance(by: IslandConstants.volumeSeconds - 0.01)
        #expect(controller.content.presentation.primary?.id == "audio.volume")
        h.scheduler.advance(by: 0.02)
        #expect(controller.content.presentation.isIdle)
        controller.stop()
    }
}
