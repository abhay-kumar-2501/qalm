import Foundation
import Testing
@testable import QalmSensors

struct ThermalHIDTests {
    /// Recorded on this Mac (subset of the 47 services).
    static let services: [(String, Double)] = [
        ("PMU tcal", 51.82), ("PMU tdev1", -22.0), ("PMU tdev2", 56.27),
        ("PMU tdie1", 69.15), ("PMU tdie2", 62.76), ("PMU tdie10", 62.84),
        ("PMU2 tcal", 51.82), ("PMU2 tdev3", -21.83), ("PMU2 tdie1", 55.72), ("PMU2 tdie2", 54.92),
        ("NAND CH0 temp", 53.0), ("gas gauge battery", 30.4),
    ]

    @Test func maxAvgAndVector() throws {
        let r = Dictionary(HIDThermalProbe.readings(Self.services).map { ($0.id, $0.value) }, uniquingKeysWith: { a, _ in a })
        #expect(r["thermal.soc.max"]?.number == 69.15)
        let avg = (69.15 + 62.76 + 62.84 + 55.72 + 54.92) / 5
        #expect(abs(try #require(r["thermal.soc.avg"]?.number) - avg) < 1e-9)
        #expect(r["thermal.soc.sensors"]?.vector == [69.15, 62.76, 62.84, 55.72, 54.92])
        #expect(r["thermal.ssd"]?.number == 53)
    }

    @Test func tcalTdevAndColdValuesAreDropped() {
        #expect(!HIDThermalProbe.isDieSensor("PMU tcal"))
        #expect(!HIDThermalProbe.isDieSensor("PMU tdev2"))
        #expect(!HIDThermalProbe.isDieSensor("gas gauge battery"))
        #expect(HIDThermalProbe.isDieSensor("PMU2 tdie10"))
        let cold = HIDThermalProbe.readings([("PMU tdie1", -21.9), ("PMU tdie2", 40)])
        #expect(cold.first { $0.id == "thermal.soc.sensors" }?.value.vector == [40])
        #expect(HIDThermalProbe.readings([("PMU tdie1", -30)]).isEmpty)
    }

    @Test func pressureLevels() {
        #expect(ThermalPressureProbe.text(0) == "Nominal")
        #expect(ThermalPressureProbe.text(4) == "Sleeping")
        #expect(ThermalPressureProbe.text(9) == "Level 9")
        #expect(ThermalStateProbe.text(.serious) == "Serious")
    }
}
