import Foundation
import IOKit.ps
import QalmCore
import Testing
@testable import QalmSensors

/// `battery.timeRemaining` is emitted with every power event, so the hub never keeps an older
/// time (the old time to empty after plugging in) while macOS is still estimating.
@Suite struct PowerSourcesReadTests {
    func battery(percent: Int, charging: Bool, toFull: Int? = nil, toEmpty: Int? = nil) -> [String: Any] {
        var b: [String: Any] = [kIOPSCurrentCapacityKey: percent, kIOPSMaxCapacityKey: 100, kIOPSIsChargingKey: charging]
        if let toFull { b[kIOPSTimeToFullChargeKey] = toFull }
        if let toEmpty { b[kIOPSTimeToEmptyKey] = toEmpty }
        return b
    }

    func timeRemaining(_ readings: [MetricReading]) -> MetricValue? {
        readings.first { $0.id == "battery.timeRemaining" }?.value
    }

    @Test func knownTimesAreSeconds() {
        let charging = PowerSourcesProbe.read(battery: battery(percent: 96, charging: true, toFull: 26), adapter: nil,
                                              providing: kIOPMACPowerKey, lowPower: false)
        #expect(timeRemaining(charging) == .number(26 * 60))
        let draining = PowerSourcesProbe.read(battery: battery(percent: 80, charging: false, toEmpty: 370), adapter: nil,
                                              providing: kIOPMBatteryPowerKey, lowPower: false)
        #expect(timeRemaining(draining) == .number(370 * 60))
    }

    @Test func estimatingIsEmittedExplicitly() {
        for minutes in [-1, 0, 65535] {
            let readings = PowerSourcesProbe.read(battery: battery(percent: 96, charging: true, toFull: minutes),
                                                  adapter: nil, providing: kIOPMACPowerKey, lowPower: false)
            #expect(timeRemaining(readings) == .text("Estimating…"))
        }
        let missing = PowerSourcesProbe.read(battery: battery(percent: 50, charging: false), adapter: nil,
                                             providing: kIOPMBatteryPowerKey, lowPower: false)
        #expect(timeRemaining(missing) == .text("Estimating…"))
    }

    @Test func onACNotChargingHasNoTime() {
        let held = PowerSourcesProbe.read(battery: battery(percent: 80, charging: false, toEmpty: -1), adapter: nil,
                                          providing: kIOPMACPowerKey, lowPower: false)
        #expect(timeRemaining(held) == .text("Not charging"))
    }
}
