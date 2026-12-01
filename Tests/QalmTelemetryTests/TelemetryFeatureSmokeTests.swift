import QalmCore
import Testing
@testable import QalmTelemetry

/// Placeholder so the test target exists from day 1; owner C adds real suites.
@MainActor @Suite struct TelemetryFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(TelemetryFeature.id == .telemetry)
    }
}
