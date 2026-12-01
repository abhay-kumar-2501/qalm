import Foundation
import Testing
@testable import QalmCore

@Suite struct ReadoutPinTests {
    /// `island.readout.fields` is shared by the readout and Telemetry's pin: JSON written by
    /// the readout's former field type, or before the charging substitute existed, still decodes.
    @Test func oldReadoutFieldJSONDecodesAsReadoutPins() throws {
        let beforeSubstitute = Data(#"[{"metric":"cpu.load.total","format":"bare"}]"#.utf8)
        #expect(try JSONDecoder().decode([ReadoutPin].self, from: beforeSubstitute) == [ReadoutPin(metric: "cpu.load.total")])
        let withSubstitute = Data(#"[{"metric":"power.systemLoad","format":"shortLabel","chargingSubstitute":"battery.power"}]"#.utf8)
        #expect(try JSONDecoder().decode([ReadoutPin].self, from: withSubstitute)
                == [ReadoutPin(metric: "power.systemLoad", format: .shortLabel, chargingSubstitute: "battery.power")])
        #expect(ReadoutPin.Format.allCases.map(\.rawValue) == ["glyph", "shortLabel", "bare"])
    }

    @Test func everyFormatAndTheSubstituteSurviveJSON() throws {
        let pins = ReadoutPin.Format.allCases.map { ReadoutPin(metric: "cpu.load.total", format: $0) }
            + [ReadoutPin(metric: "power.systemLoad", chargingSubstitute: "battery.power")]
        #expect(try JSONDecoder().decode([ReadoutPin].self, from: JSONEncoder().encode(pins)) == pins)
    }
}
