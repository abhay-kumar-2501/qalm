import QalmCore
import Testing
@testable import QalmScale

/// Placeholder so the test target exists from day 1; owner D adds real suites.
@MainActor @Suite struct ScaleFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(ScaleFeature.id == .scale)
    }
}
