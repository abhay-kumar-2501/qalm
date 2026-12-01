import Foundation
import Testing
@testable import QalmSensors

struct SMCDecodeTests {
    @Test func paramLayoutIs80Bytes() {
        #expect(MemoryLayout<SMCParam>.size == 80)
        #expect(MemoryLayout<SMCParam>.offset(of: \SMCParam.result) == 40)
        #expect(SMCParam.layoutIsValid)
    }

    @Test func onlyReadCommands() {
        #expect(SMCClient.Command.read.rawValue == 5)
        #expect(SMCClient.Command.keyAtIndex.rawValue == 8)
        #expect(SMCClient.Command.keyInfo.rawValue == 9)
    }

    @Test func floatIsLittleEndian() throws {
        // 22.469 °C (TAOL) as recorded.
        let bytes = withUnsafeBytes(of: Float(22.469).bitPattern.littleEndian) { Array($0) }
        #expect(abs(try #require(SMCDecode.number(type: "flt ", bytes: bytes)) - 22.469) < 0.0001)
        #expect(SMCDecode.number(type: "flt ", bytes: [0, 0]) == nil)
        #expect(SMCDecode.number(type: "flt ", bytes: [0, 0, 0xC0, 0x7F]) == nil, "NaN is dropped")
    }

    @Test func integersAreLittleEndian() {
        // B0DC = 4629 (design capacity), recorded as 15 12.
        #expect(SMCDecode.number(type: "ui16", bytes: [0x15, 0x12]) == 4629)
        #expect(SMCDecode.number(type: "ui32", bytes: [0xFF, 0xFF, 0, 0]) == 65535)
        #expect(SMCDecode.number(type: "si16", bytes: [0x18, 0xFC]) == -1000)
        #expect(SMCDecode.number(type: "ui8 ", bytes: [0]) == 0)
    }

    @Test func keyCountIsBigEndian() {
        // #KEY read as 00 00 08 51 on this Mac: 2129 keys.
        #expect(SMCDecode.keyCount([0x00, 0x00, 0x08, 0x51]) == 2129)
    }

    @Test func legacyFixedPoint() {
        #expect(SMCDecode.number(type: "sp78", bytes: [0x28, 0x80]) == 40.5)
        #expect(SMCDecode.number(type: "sp78", bytes: [0xFF, 0x00]) == -1)
        #expect(SMCDecode.number(type: "fpe2", bytes: [0x17, 0x70]) == 1500)
        #expect(SMCDecode.number(type: "hex_", bytes: [1, 2]) == nil)
    }

    @Test func lowestOfEachSetOfThree() {
        // Recorded P-cluster keys (sets Tp00-02, Tp04-06, Tp0U-0f, Tp1A-C).
        let readings: [String: Double] = [
            "Tp00": 97.0, "Tp01": 104.1, "Tp02": 107.8,
            "Tp04": 96.9, "Tp05": 104.0, "Tp06": 108.0,
            "Tp0U": 99.3, "Tp0V": 106.4, "Tp0W": 112.8,
            "Tp0X": 100.3, "Tp0Y": 107.4, "Tp0Z": 114.3,
            "Tp0a": 101.2, "Tp0b": 108.3, "Tp0c": 114.8,
            "Tp1A": 90.2, "Tp1B": 98.5, "Tp1C": 104.5,
        ]
        #expect(SMCKeySelection.setMinima(readings) == [97.0, 96.9, 99.3, 100.3, 101.2, 90.2])
        let minima: [Double] = [97.0, 96.9, 99.3, 100.3, 101.2, 90.2]
        let mean = minima.reduce(0, +) / Double(minima.count)
        #expect(abs((SMCKeySelection.clusterTemperature(readings) ?? 0) - mean) < 1e-9)
        #expect(SMCKeySelection.clusterTemperature([:]) == nil)
    }

    @Test func pairsAndGapsFormTheirOwnSets() {
        // Tg0C/Tg0D and Tg0G/Tg0H are separate runs (E, F missing).
        let readings: [String: Double] = ["Tg0C": 73.5, "Tg0D": 78.1, "Tg0G": 74.8, "Tg0H": 79.4]
        #expect(SMCKeySelection.setMinima(readings) == [73.5, 74.8])
    }

    @Test func characterOrder() {
        #expect(SMCKeySelection.ordinal("9") == 9)
        #expect(SMCKeySelection.ordinal("A") == 10)
        #expect(SMCKeySelection.ordinal("a") == 36)
        #expect(SMCKeySelection.ordinal("-") == nil)
    }

    @Test func railsAndCooling() {
        #expect(SMCProbe.railsText([("system", 6.16), ("DC in", 28.6), ("bad", 900)]) == "system 6.16 W · DC in 28.60 W")
        #expect(SMCProbe.railsText([]) == nil)
        #expect(SMCProbe.coolingText(hasFan: false) == "PASSIVE · NO FAN")
    }
}
