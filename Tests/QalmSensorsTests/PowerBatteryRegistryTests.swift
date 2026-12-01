import Foundation
import QalmCore
import Testing
@testable import QalmSensors

/// Battery registry dictionaries → readings, with the values recorded in SENSORS.md section 4.
struct PowerBatteryRegistryTests {
    /// Recorded on this Mac (SENSORS.md 4), scrubbed: no `Serial`.
    static var fixture: [String: Any] { [
        "AppleRawMaxCapacity": 4566, "AppleRawCurrentCapacity": 762, "DesignCapacity": 4629,
        "CycleCount": 88, "DesignCycleCount9C": 1000,
        "Temperature": 2960, "VirtualTemperature": 2269,
        "Voltage": 11581, "Amperage": 1862, "InstantAmperage": 1862,
        "PermanentFailureStatus": 0, "BatteryCellDisconnectCount": 0, "DeviceName": "bq40z651",
        "BatteryData": [
            "CellVoltage": [3858, 3862, 3861], "Qmax": [4926, 4893, 4864], "WeightedRa": [63, 72, 78],
            "DailyMinSoc": 13, "DailyMaxSoc": 76, "ChemID": 29845, "Serial": "MUST-NOT-APPEAR",
            "LifetimeData": [
                "MaximumTemperature": 37, "MinimumTemperature": 2, "AverageTemperature": 216,
                "MaximumChargeCurrent": 5317, "MaximumDischargeCurrent": -3189,
                "MaximumPackVoltage": 13374, "MinimumPackVoltage": 10205, "TotalOperatingTime": 13300,
            ] as [String: Any],
        ] as [String: Any],
        "PowerTelemetryData": [
            "SystemPowerIn": 28610, "SystemLoad": 7050, "AdapterEfficiencyLoss": 698, "BatteryPower": 21563,
            "SystemVoltageIn": 19940, "SystemCurrentIn": 1435,
        ],
        "ChargerData": [
            "ChargingCurrent": 5453, "ChargingVoltage": 3956, "NotChargingReason": 0, "ChargerInhibitReason": 0,
            "SlowChargingReason": 0, "TimeChargingThermallyLimited": 0, "ChargerID": 14,
        ],
    ] }

    static func byID(_ readings: [MetricReading]) -> [MetricID: MetricValue] {
        Dictionary(readings.map { ($0.id, $0.value) }, uniquingKeysWith: { a, _ in a })
    }

    @Test func electricalReadings() throws {
        let r = Self.byID(BatteryElectricalProbe.read(Self.fixture))
        #expect(try #require(r["battery.voltage"]?.number) == 11.581)
        #expect(r["battery.amperage"]?.number == 1862)
        #expect(r["battery.cellVoltages"]?.vector == [3.858, 3.862, 3.861])
        #expect(r["battery.cellImbalance"]?.number == 4)
        #expect(abs(try #require(r["battery.power"]?.number) - 21.564) < 0.001)
        #expect(r["power.systemIn"]?.number == 28.61)
        #expect(r["power.systemLoad"]?.number == 7.05)
        #expect(r["power.adapterLoss"]?.number == 0.698)
        #expect(r["thermal.battery"]?.number == 22.69)
    }

    @Test func dischargingCurrentIsNegative() throws {
        var d = Self.fixture
        d["InstantAmperage"] = NSNumber(value: UInt64(bitPattern: -1500))
        let r = Self.byID(BatteryElectricalProbe.read(d))
        #expect(r["battery.amperage"]?.number == -1500)
        #expect(try #require(r["battery.power"]?.number) < 0)
        d["InstantAmperage"] = NSNumber(value: UInt32(bitPattern: -1500))
        #expect(Self.byID(BatteryElectricalProbe.read(d))["battery.amperage"]?.number == -1500)
    }

    @Test func healthReadings() throws {
        let r = Self.byID(BatteryHealthProbe.read(Self.fixture))
        #expect(abs(try #require(r["battery.health"]?.number) - 98.639) < 0.01)
        #expect(r["battery.cycles"]?.number == 88)
        #expect(r["battery.designCycles"]?.number == 1000)
        #expect(r["battery.designCapacity"]?.number == 4629)
        #expect(r["battery.maxCapacity"]?.number == 4566)
        #expect(r["battery.rawCharge"]?.number == 762)
        #expect(r["battery.cellHealth"]?.text == "Qmax 4926/4893/4864 mAh · Ra 63/72/78 mΩ")
        #expect(r["battery.failureStatus"]?.text == "No permanent failure")
        #expect(r["battery.dailySoc"]?.text == "13–76%")
        #expect(r["battery.lifetime"]?.text
            == "2–37 °C (avg 21.6 °C) · charge max 5.32 A · discharge max 3.19 A · pack 10.21–13.37 V")
        #expect(r["battery.gauge"]?.text == "bq40z651 · ChemID 29845")
        #expect(r["battery.chargerData"]?.text
            == "5453 mA at 3956 mV/cell · thermally limited 0 s · slow-charge reason 0 · charger ID 14")
        #expect(r["battery.notChargingReason"] == nil, "zero reason is not shown")
        let all = BatteryHealthProbe.read(Self.fixture).compactMap(\.value.text).joined()
        #expect(!all.contains("MUST-NOT-APPEAR"))
    }

    @Test func notChargingReasonTable() {
        #expect(BatteryHealthProbe.notChargingText(reason: 0, inhibit: 0) == nil)
        #expect(BatteryHealthProbe.notChargingText(reason: 4, inhibit: 0)
            == "NotChargingReason 0x4 (bits 2) · meaning not documented by Apple")
        #expect(BatteryHealthProbe.notChargingText(reason: 0x1001, inhibit: 2)
            == "NotChargingReason 0x1001 (bits 0,12) · ChargerInhibitReason 0x2 (bits 1) · meaning not documented by Apple")
        #expect(BatteryHealthProbe.bits(0) == "")
    }

    @Test func nonZeroReasonIsShown() {
        var d = Self.fixture
        d["ChargerData"] = ["NotChargingReason": 4, "ChargerInhibitReason": 0]
        let r = Self.byID(BatteryHealthProbe.read(d))
        #expect(r["battery.notChargingReason"]?.text?.hasPrefix("NotChargingReason 0x4") == true)
    }

    @Test func serialIsNeverRead() {
        #expect(BatteryValues.forbiddenKeys.contains("Serial"))
        #expect(!BatteryElectricalProbe.keys.contains("Serial"))
        #expect(!BatteryHealthProbe.keys.contains("Serial"))
    }

    @Test func assertionSummary() {
        let list: [[String: Any]] = [
            ["AssertType": "PreventUserIdleDisplaySleep", "Process Name": "Amphetamine", "AssertLevel": 255],
            ["AssertType": "PreventUserIdleSystemSleep", "Process Name": "Amphetamine", "AssertLevel": 255],
            ["AssertType": "NoIdleSleepAssertion", "Process Name": "Claude", "AssertLevel": 255],
            ["AssertType": "UserIsActive", "Process Name": "WindowServer", "AssertLevel": 255],
            ["AssertType": "PreventSystemSleep", "Process Name": "off", "AssertLevel": 0],
        ]
        #expect(PowerAssertionsProbe.summary(list) == "Amphetamine (display, system) · Claude (system)")
        #expect(PowerAssertionsProbe.summary([]) == "Nothing")
    }
}
