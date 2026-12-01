import QalmCore
import Testing
@testable import QalmAutomations

/// Placeholder so the test target exists from day 1; owner H adds real suites.
@MainActor @Suite struct AutomationsFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(AutomationsFeature.id == .automations)
    }
}
