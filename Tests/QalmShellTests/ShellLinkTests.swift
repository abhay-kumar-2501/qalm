import Testing
@testable import qalm

/// The shell's views are reachable from tests through `@testable import qalm` (the render kit
/// renders them from this target).
@MainActor @Suite struct ShellLinkTests {
    @Test func shellEnvironmentBuildsOverFakes() {
        let env = makeShellEnvironment()
        #expect(env.features.isEmpty && env.center == nil)
        #expect(CheatSheetModel(hotkeys: env.context.hotkeys).sheet.bound.count > 0)
    }
}
