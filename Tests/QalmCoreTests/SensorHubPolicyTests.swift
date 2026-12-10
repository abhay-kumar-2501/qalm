import Testing
@testable import QalmCore

@Suite struct SensorHubPolicyTests {
    @Test func islandAloneStartsHub() { #expect(SensorHubPolicy.shouldRun(islandOn: true, sensorsOn: false)) }
    @Test func sensorsAloneStartsHub() { #expect(SensorHubPolicy.shouldRun(islandOn: false, sensorsOn: true)) }
    @Test func bothOnStartsHub() { #expect(SensorHubPolicy.shouldRun(islandOn: true, sensorsOn: true)) }
    @Test func bothOffStopsHub() { #expect(!SensorHubPolicy.shouldRun(islandOn: false, sensorsOn: false)) }
}
