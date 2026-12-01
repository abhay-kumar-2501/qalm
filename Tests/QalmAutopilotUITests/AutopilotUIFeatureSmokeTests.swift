import QalmCore
import Testing
@testable import QalmAutopilotUI

/// Placeholder so the test target exists from day 1; owner G adds real suites.
@MainActor @Suite struct AutopilotUIFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(AutopilotUIFeature.id == .autopilot)
    }
}
