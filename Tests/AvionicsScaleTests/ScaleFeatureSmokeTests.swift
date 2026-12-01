import AvionicsCore
import Testing
@testable import AvionicsScale

/// Placeholder so the test target exists from day 1; owner D adds real suites.
@MainActor @Suite struct ScaleFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(ScaleFeature.id == .scale)
    }
}
