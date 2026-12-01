import Foundation
import Testing
@testable import QalmSensors

struct LidAngleTests {
    @Test func decodesFeatureReportOne() {
        // Recorded on this Mac: 01 56 00 (86°) and 01 51 00 (81°).
        #expect(LidAngleSensor.decode([0x01, 0x56, 0x00]) == 86)
        #expect(LidAngleSensor.decode([0x01, 0x51, 0x00]) == 81)
        #expect(LidAngleSensor.decode([0x01, 0x2C, 0x01]) == 300)
    }

    @Test func rejectsOtherReports() {
        #expect(LidAngleSensor.decode([0x03, 0xE9, 0x48]) == nil)
        #expect(LidAngleSensor.decode([0x01, 0x56]) == nil)
        #expect(LidAngleSensor.decode([0x01, 0xFF, 0x01]) == nil, "511 is not an angle")
    }
}
