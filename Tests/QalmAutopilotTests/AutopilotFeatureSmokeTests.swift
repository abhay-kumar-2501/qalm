import QalmCore
import Testing
@testable import QalmAutopilot

/// Placeholder so the test target exists from day 1; owner F adds real suites.
@MainActor @Suite struct AutopilotFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(AutopilotFeature.id == .autopilot)
    }
}
