import Testing
@testable import QalmIsland

/// Island tests never touch the real Mac: a harness-built controller or feature makes no live
/// app system (Core Audio process list, running apps), window system or menu bar presence reader.
@MainActor struct IslandHarnessIsolationTests {
    // The body stays synchronous (no await between the snapshot and the expects): other suites
    // build live systems in parallel, and a suspension point would let their counts leak in.
    @Test func harnessControllerMakesNoLiveSystems() {
        let apps = LiveIslandAppSystem.created, windows = LiveIslandSystem.created
        let presence = LiveMenuBarPresence.created
        let harness = IslandHarness()
        harness.settings.set(.islandVisible, true)
        let controller = harness.makeController()
        controller.start()
        let feature = harness.makeFeature()
        feature.start()
        _ = feature.makeSettingsView()
        feature.stop()
        controller.stop()
        #expect(LiveIslandAppSystem.created == apps)
        #expect(LiveIslandSystem.created == windows)
        #expect(LiveMenuBarPresence.created == presence)
    }
}
