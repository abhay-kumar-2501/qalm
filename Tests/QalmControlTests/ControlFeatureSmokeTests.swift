import QalmCore
import Testing
@testable import QalmControl

/// Placeholder so the test target exists from day 1; owner E adds real suites.
@MainActor @Suite struct ControlFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(ControlFeature.id == .control)
    }
}
