import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// Volume and brightness levels in the Island's wings (acceptance D2, G6, G8, H6, F3, A1, C3).
/// Fakes only: no window, no real clock, no real sleeping.
@MainActor @Suite struct IslandLevelsTests {
    let scheduler = ManualScheduler()
    let hub: FakeSensorHub
    let log: ActivityLog
    let sources: IslandSystemSources

    init() { self.init(catalog: islandDescriptors()) }

    init(catalog: [MetricDescriptor]) {
        hub = FakeSensorHub(catalog: catalog)
        log = ActivityLog(scheduler: scheduler)
        sources = IslandSystemSources(environment: .init(hub: hub, activities: log.center, verbs: VerbRegistry(),
                                                         appName: { $0 }, scheduler: scheduler))
    }

    func seedBuiltInSpeakers(volume: Double = 40) {
        hub.publish("audio.output.volume", .number(volume))
        hub.publish("audio.output.device", .text("MacBook Air Speakers"))
        hub.publish("audio.output.muted", .flag(false))
    }

    func mark(_ activity: Activity?) -> IslandLevelMark? { activity.map { IslandFace($0).levelMark } ?? nil }

    // MARK: Pure rules

    @Test func theMarkFollowsThePressDirectionAndMaxWins() {
        #expect(IslandLevels.mark(from: 0.40, to: 0.4625) == .up)
        #expect(IslandLevels.mark(from: 0.40, to: 0.3375) == .down)
        #expect(IslandLevels.mark(from: 0.40, to: 0.40) == nil)
        #expect(IslandLevels.mark(from: nil, to: 0.5) == nil)           // the first value is a state, not a press
        #expect(IslandLevels.mark(from: 0.95, to: 1) == .max)
        #expect(IslandLevels.mark(from: 1, to: 1) == .max)               // pressing up at the top still says max
        #expect(IslandLevels.resting(level: 1) == .max)
        #expect(IslandLevels.resting(level: 0.5) == nil)
        #expect(IslandLevels.volumeSymbol(level: 0, muted: false) == "speaker.slash.fill")
        #expect(IslandLevels.volumeSymbol(level: 0.5, muted: true) == "speaker.slash.fill")
        #expect(IslandLevels.volumeSymbol(level: 1, muted: false) == "speaker.wave.3.fill")
    }

    // MARK: D2 / G6: every press shows, with a direction that fades

    @Test func everyPressShowsTheLevelWithADirectionThatFadesAndTheLevelStays() throws {
        sources.update(enabled: [.audio], needsFocusState: false)   // production order: install, then the state
        seedBuiltInSpeakers()
        hub.publish("audio.output.volume", .number(46.25))
        var posts = log.posts("audio.volume")
        #expect(posts.count == 1)
        #expect(mark(posts.last) == .up)
        #expect(IslandFace(try #require(posts.last)).value == .text("46%"))
        scheduler.advance(by: IslandLevels.markSeconds)                   // the direction fades; the level stays
        posts = log.posts("audio.volume")
        #expect(posts.count == 2)
        #expect(mark(posts.last) == nil)
        #expect(IslandFace(try #require(posts.last)).value == .text("46%"))
        #expect(posts.last?.lifetime == .transient(seconds: IslandConstants.volumeSeconds - IslandLevels.markSeconds))
        hub.publish("audio.output.volume", .number(40))
        #expect(mark(log.posts("audio.volume").last) == .down)
        scheduler.advance(by: IslandLevels.markSeconds)
        #expect(mark(log.posts("audio.volume").last) == nil)
    }

    @Test func brightnessPressesShowADirectionToo() {
        sources.update(enabled: [.brightness], needsFocusState: false)   // install first, as in the app
        hub.publish("display.brightnessEvents", .vector([200, 50, 0]))    // the state
        #expect(log.posts("display.brightness").isEmpty)
        hub.publish("display.brightnessEvents", .vector([240, 56.25, 0])) // the very first press
        #expect(mark(log.posts("display.brightness").last) == .up)
        hub.publish("display.brightnessEvents", .vector([200, 50, 0]))
        #expect(mark(log.posts("display.brightness").last) == .down)
        scheduler.advance(by: IslandLevels.markSeconds)
        #expect(mark(log.posts("display.brightness").last) == nil)
        #expect(log.posts("display.brightness").last?.subtitle == "200 nits")
    }

    // MARK: H6: key repeat

    @Test func aHeldKeyUpdatesOneReadoutInPlaceWithOneTimerAndNoLag() throws {
        seedBuiltInSpeakers(volume: 0)
        sources.update(enabled: [.audio], needsFocusState: false)
        for step in 1...16 {
            hub.publish("audio.output.volume", .number(Double(step) * 6.25))
            scheduler.advance(by: 0.03)                                    // a key-repeat interval
            #expect(scheduler.pending == (step == 16 ? 1 : 2))                                // the readout's lifetime + one fade timer, never stacked
        }
        let posts = log.posts("audio.volume")
        #expect(posts.count == 16)                                         // one post per press, nothing extra
        #expect(Set(posts.map(\.id)) == ["audio.volume"])
        #expect(posts.dropLast().allSatisfy { mark($0) == .up })
        #expect(mark(posts.last) == .max)                                   // 100 %
        let final = try #require(posts.last)
        #expect(IslandFace(final).value == .text("100%"))
        scheduler.advance(by: IslandLevels.markSeconds)                    // the "+" fades, "max" stays
        #expect(mark(log.posts("audio.volume").last) == .max)
        #expect(log.posts("audio.volume").count == 16)                      // max needs no fade post
        scheduler.advance(by: 5)
        #expect(scheduler.pending == 0)
        #expect(log.center.current.isEmpty)
    }

    @Test func releasingTheKeyOnlyDropsTheDirectionAfterTheLastPress() {
        seedBuiltInSpeakers()
        sources.update(enabled: [.audio], needsFocusState: false)
        hub.publish("audio.output.volume", .number(46.25))
        scheduler.advance(by: 0.5)
        hub.publish("audio.output.volume", .number(52.5))                  // re-arms: the fade restarts
        scheduler.advance(by: 0.5)
        #expect(mark(log.posts("audio.volume").last) == .up)               // 0.5 s after the last press
        scheduler.advance(by: 0.3)
        #expect(mark(log.posts("audio.volume").last) == nil)
    }

    @Test func stoppingTheSourceLeavesNoTimer() {
        seedBuiltInSpeakers()
        sources.update(enabled: [.audio], needsFocusState: false)
        hub.publish("audio.output.volume", .number(50))
        #expect(scheduler.pending == 2)                                    // the readout's lifetime + the fade
        let posts = log.posts("audio.volume").count
        sources.stop()
        #expect(scheduler.pending == 1)                                    // the fade is gone; only the lifetime remains
        scheduler.advance(by: 5)
        #expect(log.posts("audio.volume").count == posts)                  // no fade re-post
        #expect(scheduler.pending == 0)
        #expect(hub.activeSubscriptions.isEmpty)
    }

    @Test func theFirstPressAfterInstallShowsADirection() {
        sources.update(enabled: [.audio], needsFocusState: false)          // as in the app: install, then state
        seedBuiltInSpeakers(volume: 40)
        hub.publish("audio.output.volume", .number(46.25))
        #expect(mark(log.posts("audio.volume").last) == .up)
        scheduler.advance(by: 5)
        hub.publish("audio.output.volume", .number(40))
        #expect(mark(log.posts("audio.volume").last) == .down)
    }

    @Test func aRouteChangeEndsThePressWithNoStaleRepost() {
        seedBuiltInSpeakers()
        sources.update(enabled: [.audio], needsFocusState: false)
        hub.publish("audio.output.volume", .number(46.25))
        let before = log.posts("audio.volume").count
        scheduler.advance(by: 0.3)
        hub.publish([MetricReading(id: "audio.output.device", value: .text("AirPods Pro")),
                     MetricReading(id: "audio.output.transport", value: .text("Bluetooth")),
                     MetricReading(id: "audio.output.volume", value: .number(20))])
        scheduler.advance(by: 5)
        #expect(log.posts("audio.volume").count == before)                 // no "Volume 46%" after the route post
        #expect(log.posts("audio.route").count == 1)
    }

    // The mark sits in the left wing, after the icon and the device name: that wing must still fit the cap.
    @Test func aLevelWithADeviceNameAndTheMarkSlotStaysWithinTheWingCap() {
        let activity = Activity(id: "audio.volume", kind: .audio, lifetime: .ongoing,
                                glyph: ActivityGlyph(symbol: "speaker.wave.2.fill"), readout: .level(1),
                                title: "Volume", subtitle: "100%", rows: [(IslandFace.outputRowLabel, "AirPods Pro")])
        let face = IslandFace(activity).compactForWings()
        #expect(face.wingDevice != nil)
        let content = IslandText.wingContent(face)
        guard case .wings(let wings) = IslandPlanner.collapsedMode(content, leftSpan: 400, rightSpan: 400) else {
            Issue.record("expected wings")
            return
        }
        #expect(wings.side <= IslandConstants.maximumWing)
        #expect(abs(wings.left - wings.right) <= 1)
    }

    // MARK: G6: mute and max

    @Test func zeroAndMutedShowTheMuteIconAndMaxShowsTheMaxMark() throws {
        seedBuiltInSpeakers()
        sources.update(enabled: [.audio], needsFocusState: false)
        hub.publish("audio.output.volume", .number(0))
        let zero = try #require(log.posts("audio.volume").last)
        #expect(zero.glyph.symbol == "speaker.slash.fill")
        #expect(IslandFace(zero).value == .text("0%"))
        #expect(mark(zero) == .down)
        hub.publish("audio.output.volume", .number(50))
        hub.publish("audio.output.muted", .flag(true))
        let muted = try #require(log.posts("audio.volume").last)
        #expect(muted.glyph.symbol == "speaker.slash.fill")
        #expect(IslandFace(muted).value == .text("Muted"))
        #expect(mark(muted) == nil)                                         // no direction on a mute toggle
        hub.publish("audio.output.muted", .flag(false))
        #expect(log.posts("audio.volume").last?.glyph.symbol == "speaker.wave.2.fill")
        hub.publish("audio.output.volume", .number(100))
        let top = try #require(log.posts("audio.volume").last)
        #expect(mark(top) == .max)
        #expect(top.glyph.symbol == "speaker.wave.3.fill")
    }

    // MARK: H6: an output with no volume control

    @Test func anOutputWithNoVolumeControlSaysSoInsteadOfANumber() throws {
        seedBuiltInSpeakers()
        sources.update(enabled: [.audio], needsFocusState: false)
        hub.publish([MetricReading(id: "audio.output.device", value: .text("LG HDR 4K")),
                     MetricReading(id: "audio.output.transport", value: .text("HDMI"))])   // no volume with it
        let route = try #require(log.posts("audio.route").last)
        #expect(route.readout == .text(IslandLevels.noVolumeText))
        #expect(route.glyph.symbol == "tv")
        #expect(route.subtitle == IslandLevels.noVolumeMessage)
        #expect(IslandFace(route).value == .text("No level"))
        #expect(IslandLevels.noVolumeText.count <= Activity.maxReadoutCharacters)
        // A mute toggle there still shows as mute; an unmute says "no level", never a stale 40 %.
        hub.publish("audio.output.muted", .flag(true))
        #expect(IslandFace(try #require(log.posts("audio.volume").last)).value == .text("Muted"))
        hub.publish("audio.output.muted", .flag(false))
        let unmuted = try #require(log.posts("audio.volume").last)
        #expect(unmuted.readout == .text(IslandLevels.noVolumeText))
        #expect(!IslandFace(unmuted).value.isNumeric)
        // Back to the speakers: their own volume shows as usual.
        hub.publish([MetricReading(id: "audio.output.device", value: .text("MacBook Air Speakers")),
                     MetricReading(id: "audio.output.transport", value: .text("Built-in")),
                     MetricReading(id: "audio.output.volume", value: .number(30))])
        hub.publish("audio.output.volume", .number(36.25))
        let back = try #require(log.posts("audio.volume").last)
        #expect(back.readout == .level(0.3625))
        #expect(mark(back) == .up)
    }

    // MARK: H6: brightness on a display that has none

    @Test func brightnessIsAbsentWhenTheMacReadsNone() {
        let none = IslandLevelsTests(catalog: islandDescriptors().filter { $0.id != "display.brightnessEvents" })
        none.sources.update(enabled: [.brightness], needsFocusState: false)
        none.hub.publish("audio.output.volume", .number(30))               // other keys still work
        #expect(none.log.posts("display.brightness").isEmpty)
        let h = IslandHarness(catalog: islandDescriptors().filter { $0.id != "display.brightnessEvents" })
        let model = IslandSettingsModel(context: h.context)
        #expect(!model.brightnessSupported)
        #expect(model.shownReadoutKinds == [.audio])
        let supported = IslandSettingsModel(context: IslandHarness().context)
        #expect(supported.shownReadoutKinds == [.audio, .brightness])
    }

    // MARK: F3: the wings stay mirror-symmetric

    @Test func levelWingsAreSymmetricAndNeverResizeWhateverTheMarkOrValue() throws {
        let geometry = IslandGeometry(screen: defaultBuiltIn)
        let notch = try #require(geometry.notch)
        var widths: Set<CGFloat> = []
        var faces: [IslandFace] = []
        for level in [0.0, 0.05, 0.62, 1.0] {
            for mark in [nil, IslandLevelMark.up, .down, .max] {
                var face = IslandFace(Activity(id: "audio.volume", kind: .audio, lifetime: .ongoing,
                                               glyph: ActivityGlyph(symbol: "speaker.wave.2.fill"),
                                               readout: .level(level), title: "Volume",
                                               subtitle: IslandFace.percent(level)))
                face.levelMark = mark
                faces.append(face.compactForWings())
            }
        }
        faces.append(IslandFace(Activity(id: "x", kind: .audio, lifetime: .ongoing, glyph: ActivityGlyph(symbol: "tv"),
                                         readout: .text("No level"), title: "LG")).compactForWings())
        for face in faces.dropLast() {
            let content = IslandText.wingContent(face)
            guard case .wings(let wings) = IslandPlanner.collapsedMode(content, leftSpan: 300, rightSpan: 300) else {
                Issue.record("expected wings")
                continue
            }
            #expect(abs(wings.left - wings.right) <= 1)
            #expect(wings.leftEar == wings.rightEar)
            widths.insert(wings.left)
            let rect = geometry.rect(for: .wings(wings))
            #expect(abs((notch.minX - rect.minX) - (rect.maxX - notch.maxX)) <= 1)
        }
        #expect(widths.count == 1)                                          // one shape for every level and mark
        // The no-volume wing is symmetric too.
        guard case .wings(let wings) = IslandPlanner.collapsedMode(IslandText.wingContent(faces.last!), leftSpan: 300,
                                                                   rightSpan: 300) else {
            Issue.record("expected wings")
            return
        }
        #expect(abs(wings.left - wings.right) <= 1)
    }

    @Test func theLevelsFaceIsTealRoundedMonospacedDigits() {
        #expect(IslandText.width("000%", rounded: true) == IslandText.width("888%", rounded: true))
        #expect(IslandText.width("1%", rounded: true) < IslandText.width("100%", rounded: true))
    }

    // MARK: G8: Reduce Motion

    @Test func reduceMotionSwapsAtOnceInsteadOfAnimating() {
        #expect(IslandLevelMarkView.animation(reduceMotion: true) == nil)
        #expect(IslandLevelMarkView.animation(reduceMotion: false) != nil)
        #expect(IslandMotion.value(reduceMotion: true) == nil)             // digits and bar: no spring
        #expect(IslandMotion.value(reduceMotion: false) != nil)
    }

    // MARK: A1 / C3: no separate pill, an old stored choice never hides the Island's levels

    @Test func aStoredNextToThePopUpChoiceMovesToTheIslandOnce() {
        let settings = InMemorySettings()
        #expect(settings.get(.levelsPlacement) == .island)                 // default: no separate widget
        #expect(!LevelsPlacement.migrateStoredPlacement(in: settings))     // nothing stored: nothing to do

        let stored = InMemorySettings()
        stored.set(.levelsPlacement, .nextToHUD)
        #expect(LevelsPlacement.migrateStoredPlacement(in: stored))
        #expect(stored.get(.levelsPlacement) == .island)
        stored.set(.levelsPlacement, .nextToHUD)                           // chosen again on purpose: kept
        #expect(!LevelsPlacement.migrateStoredPlacement(in: stored))
        #expect(stored.get(.levelsPlacement) == .nextToHUD)

        let off = InMemorySettings()
        off.set(.levelsPlacement, .off)
        #expect(!LevelsPlacement.migrateStoredPlacement(in: off))
        #expect(off.get(.levelsPlacement) == .off)
    }

    @Test func startingTheFeatureMigratesAndTheOldPillNeverShows() {
        let h = IslandHarness()
        h.settings.set(.levelsPlacement, .nextToHUD)
        h.system.addStatusItem(x: 1001)
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)
        let presenter = LevelsPillSpy()
        let feature = IslandFeature(context: h.context, dependencies: .init(
            island: h.islandDependencies, makeReadout: { _ in nil },
            makeLevels: { LevelsCompanion(hub: $0.sensors, settings: $0.settings, dependencies: .init(
                scheduler: h.scheduler, clock: { 0 }, windows: { [] }, screen: { CGRect(x: 0, y: 0, width: 1512, height: 982) },
                presenter: presenter)) },
            readoutHost: { .fake() }))
        h.hub.publish("audio.output.volume", .number(40))
        feature.start()
        #expect(h.settings.get(.levelsPlacement) == .island)
        h.hub.publish("audio.output.volume", .number(46.25))
        #expect(feature.controller?.content.presentation.primary?.id == "audio.volume")
        #expect(presenter.shows.isEmpty)                                   // the old pill never appeared
        feature.stop()
    }

    @Test func theIslandShowsLevelsEvenWithThePillChosenAsAnOption() {
        let h = IslandHarness()
        h.settings.set(.levelsPlacement, .nextToHUD)
        h.settings.set(.levelsPlacementMigrated, true)                     // chosen after the migration
        h.system.addStatusItem(x: 1001)
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)
        let controller = h.makeController()
        controller.start()
        h.hub.publish("audio.output.volume", .number(40))
        h.hub.publish("display.brightnessEvents", .vector([200, 50, 0]))
        h.scheduler.advance(by: 1)
        h.hub.publish("audio.output.volume", .number(46.25))
        #expect(controller.content.presentation.primary?.id == "audio.volume")
        h.scheduler.advance(by: 2)
        h.hub.publish("display.brightnessEvents", .vector([240, 56.25, 0]))
        #expect(controller.content.presentation.primary?.id == "display.brightness")
        controller.stop()
    }
}

@MainActor private final class LevelsPillSpy: LevelsPresenting {
    var shows: [LevelsReadout] = []
    func show(_ readout: LevelsReadout, frame: CGRect, entrance: Bool) { shows.append(readout) }
    func hide() {}
}

private extension IslandFace.Value {
    var isNumeric: Bool {
        if case .text(let text) = self { return text.contains { $0.isNumber } }
        return false
    }
}
