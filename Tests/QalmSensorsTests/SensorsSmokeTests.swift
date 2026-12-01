import QalmCore
import Testing
@testable import QalmSensors

/// Placeholder so the test target exists from day 1; owner A adds real suites (and `TaxonomyTests`).
@MainActor @Suite struct SensorsSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(SensorsFeature.id == .sensors)
    }
}
