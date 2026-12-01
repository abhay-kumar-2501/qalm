import AvionicsCore
import Testing
@testable import AvionicsControl

/// Placeholder so the test target exists from day 1; owner E adds real suites.
@MainActor @Suite struct ControlFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(ControlFeature.id == .control)
    }
}
