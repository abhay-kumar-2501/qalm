import AvionicsCore
import Testing
@testable import AvionicsSensors

/// Placeholder so the test target exists from day 1; owner A adds real suites (and `TaxonomyTests`).
@MainActor @Suite struct SensorsSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(SensorsFeature.id == .sensors)
    }
}
