import AvionicsCore
import Testing
@testable import AvionicsCapture

/// Placeholder so the test target exists from day 1; owner D adds real suites.
@MainActor @Suite struct CaptureFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(CaptureFeature.id == .capture)
    }
}
