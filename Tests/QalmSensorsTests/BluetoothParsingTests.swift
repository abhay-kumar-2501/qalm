import Testing
import Foundation
@testable import QalmSensors

@Suite struct BluetoothParsingTests {
    /// Shape captured from this Mac with system_profiler SPBluetoothDataType -json; names,
    /// addresses and serial numbers replaced.
    static let fixture = """
    {"SPBluetoothDataType":[{
      "controller_properties":{"controller_address":"00:00:00:00:00:00","controller_chipset":"BCM_4388C2",
        "controller_discoverable":"attrib_off","controller_firmwareVersion":"23.5.224.1477",
        "controller_productID":"0x4A41","controller_state":"attrib_on","controller_transport":"PCIe"},
      "device_connected":[
        {"Test AirPods Pro":{"device_address":"00:00:00:00:00:01","device_batteryLevelCase":"8%",
          "device_batteryLevelLeft":"63%","device_batteryLevelRight":"61%","device_minorType":"Headphones",
          "device_productID":"0x2024","device_rssi":"-56","device_serialNumber":"XXXX"}},
        {"Test Keyboard":{"device_address":"00:00:00:00:00:02","device_batteryLevelMain":"80%","device_minorType":"Keyboard"}},
        {"Test Speaker":{"device_address":"00:00:00:00:00:03"}}
      ],
      "device_not_connected":[{"Test Watch":{"device_address":"00:00:00:00:00:04"}}]}]}
    """

    @Test func parsesController() throws {
        let s = try #require(BluetoothProbe.parse(Data(Self.fixture.utf8)))
        #expect(s.isOn)
        #expect(BluetoothProbe.controllerText(s) == "On · BCM_4388C2 · fw 23.5.224.1477")
    }

    @Test func parsesDevicesAndBatteries() throws {
        let s = try #require(BluetoothProbe.parse(Data(Self.fixture.utf8)))
        #expect(s.devices.map(\.name) == ["Test AirPods Pro", "Test Keyboard", "Test Speaker"])
        let pods = s.devices[0]
        #expect(pods.left == 63 && pods.right == 61 && pods.caseLevel == 8 && pods.main == nil)
        #expect(BluetoothProbe.devicesText(s) == "Test AirPods Pro (Headphones), Test Keyboard (Keyboard), Test Speaker")
        #expect(BluetoothProbe.batteryText(s) == "Test AirPods Pro: L 63% · R 61% · case 8%; Test Keyboard: 80%")
        let readings = BluetoothProbe.readings(s)
        #expect(readings.map(\.id.rawValue) == ["bluetooth.controller", "bluetooth.devices", "bluetooth.device.battery"])
    }

    @Test func offControllerWithoutDevices() throws {
        let json = #"{"SPBluetoothDataType":[{"controller_properties":{"controller_state":"attrib_off"}}]}"#
        let s = try #require(BluetoothProbe.parse(Data(json.utf8)))
        #expect(!s.isOn)
        #expect(BluetoothProbe.controllerText(s) == "Off")
        #expect(BluetoothProbe.devicesText(s) == "None")
        #expect(BluetoothProbe.batteryText(s) == "None")
    }

    @Test func rejectsOtherShapes() {
        #expect(BluetoothProbe.parse(Data("not json".utf8)) == nil)
        #expect(BluetoothProbe.parse(Data(#"{"SPBluetoothDataType":[{}]}"#.utf8)) == nil)
        #expect(BluetoothProbe.parse(Data("{}".utf8)) == nil)
    }

    @Test func percentParsing() {
        #expect(BluetoothProbe.percent("89%") == 89)
        #expect(BluetoothProbe.percent(" 5 %") == 5)
        #expect(BluetoothProbe.percent("101%") == nil)
        #expect(BluetoothProbe.percent("n/a") == nil)
        #expect(BluetoothProbe.percent(nil) == nil)
    }

    @Test func connectDisconnectDiff() {
        let old = ["a": "Pods", "b": "Speaker"]
        let new = ["b": "Speaker", "c": "Beats"]
        #expect(BluetoothConnectProbe.events(old: old, new: new) == ["connected: Beats", "disconnected: Pods"])
        #expect(BluetoothConnectProbe.events(old: new, new: new).isEmpty)
        #expect(BluetoothConnectProbe.events(old: [:], new: ["a": "Z", "b": "A"]) == ["connected: A", "connected: Z"])
    }

    @Test func bluetoothTransportFilter() {
        #expect(BluetoothConnectProbe.bluetoothTransport(FourCC.value("blue")))
        #expect(BluetoothConnectProbe.bluetoothTransport(FourCC.value("blea")))
        #expect(!BluetoothConnectProbe.bluetoothTransport(FourCC.value("bltn")))
    }
}
