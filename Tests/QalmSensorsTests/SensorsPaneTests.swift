import Foundation
import QalmCore
import Testing
@testable import QalmSensors

@MainActor @Suite struct SensorsPaneTests {
    func undocumentedFactory() -> ProbeFactory {
        ProbeFactory(UndocumentedProbe.self) { _ in
            UndocumentedProbe(descriptors: [descriptor("memory.used")]) { [.number("memory.used", 1)] }
        }
    }

    @Test func rowStates() {
        let f = [undocumentedFactory()]
        func state(catalog: Set<MetricID> = [], quarantined: Set<String> = [], on: Bool = true, undoc: Bool = true)
            -> SensorsPaneModel.ProbeState? {
            SensorsPaneModel.rows(factories: f, catalog: catalog, probeOf: { _ in "test.undocumented" },
                                  quarantined: quarantined, sensorsOn: on, undocumentedOn: undoc).first?.state
        }
        #expect(state(catalog: ["memory.used"]) == .active)
        #expect(state() == .hidden)
        #expect(state(quarantined: ["test.undocumented"]) == .quarantined)
        #expect(state(undoc: false) == .off)
        #expect(state(on: false) == .sensorsOff)
    }

    @Test func listsOnlyUndocumentedProbesWithTheirClass() {
        let rows = SensorsPaneModel.rows(factories: ProbeRegistry.all, catalog: [], probeOf: { _ in nil },
                                         quarantined: [], sensorsOn: true, undocumentedOn: true)
        #expect(!rows.isEmpty)
        #expect(rows.allSatisfy { $0.sourceClass == "U" || $0.sourceClass == "X" })
        #expect(rows.contains { $0.sourceClass == "X" })
        #expect(!rows.contains { $0.id == PowerSourcesProbe.id })
    }

    @Test func switchesWriteSettingsAndRetryClearsTheQuarantine() throws {
        let f = HubFixture()
        let file = f.directory.appendingPathComponent(Quarantine.fileName)
        try #"{"test.undocumented": "inflight"}"#.write(to: file, atomically: true, encoding: .utf8)
        let hub = f.hub([undocumentedFactory()])
        let model = SensorsPaneModel(settings: f.settings, permissions: nil) { hub }
        #expect(model.quarantinedRows.map(\.id) == ["test.undocumented"])
        model.retry("test.undocumented")
        #expect(model.quarantinedRows.isEmpty)
        #expect(model.rows.first { $0.id == "test.undocumented" }?.state == .active)
        model.undocumented = false
        #expect(f.settings.get(SettingKey<Bool>.sensorsUndocumented) == false)
        #expect(model.rows.first { $0.id == "test.undocumented" }?.state == .off)
        #expect(hub.catalog.isEmpty)
    }
}
