import AvionicsCore
import Testing
@testable import AvionicsAutopilotTools

/// Placeholder so the test target exists from day 1; owner G adds real suites.
@MainActor @Suite struct AutopilotToolsFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(AutopilotToolsFeature.id == .autopilot)
    }
}
