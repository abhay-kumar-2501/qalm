import Testing
@testable import QalmIsland

/// Island tests never touch the real Mac: a harness-built controller or feature makes no live
/// app system (Core Audio process list, running apps) and no live window system.
@MainActor struct IslandHarnessIsolationTests {
    @Test func harnessControllerMakesNoLiveSystems() {
        let apps = LiveIslandAppSystem.created, windows = LiveIslandSystem.created
        let harness = IslandHarness()
        let controller = harness.makeController()
        controller.start()
        _ = harness.makeFeature()
        #expect(LiveIslandAppSystem.created == apps)
        #expect(LiveIslandSystem.created == windows)
        controller.stop()
    }
}
