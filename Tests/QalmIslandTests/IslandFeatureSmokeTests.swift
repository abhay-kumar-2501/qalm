import QalmCore
import Testing
@testable import QalmIsland

/// Placeholder so the test target exists from day 1; owner B adds real suites.
@MainActor @Suite struct IslandFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(IslandFeature.id == .island)
    }
}
