import QalmCore
import Testing
@testable import QalmTime

/// Placeholder so the test target exists from day 1; owner B adds real suites.
@MainActor @Suite struct TimeFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(TimeFeature.id == .time)
    }
}
