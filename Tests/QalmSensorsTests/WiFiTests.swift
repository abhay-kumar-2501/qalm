import Foundation
import QalmCore
import Testing
@testable import QalmSensors

struct WiFiTests {
    @Test func bandWidthPhyAndSecurityText() {
        #expect(WiFiRadioProbe.bandText(raw: 1) == "2.4 GHz")
        #expect(WiFiRadioProbe.bandText(raw: 2) == "5 GHz")
        #expect(WiFiRadioProbe.bandText(raw: 3) == "6 GHz")
        #expect(WiFiRadioProbe.bandText(raw: 0) == nil)
        #expect(WiFiRadioProbe.widthText(raw: 1) == "20 MHz")
        #expect(WiFiRadioProbe.widthText(raw: 2) == "40 MHz")
        #expect(WiFiRadioProbe.widthText(raw: 3) == "80 MHz")
        #expect(WiFiRadioProbe.widthText(raw: 4) == "160 MHz")
        #expect(WiFiRadioProbe.widthText(raw: 0) == nil)
        #expect(WiFiRadioProbe.phyModeText(raw: 4) == "802.11n")
        #expect(WiFiRadioProbe.phyModeText(raw: 5) == "802.11ac")
        #expect(WiFiRadioProbe.phyModeText(raw: 6) == "802.11ax")
        #expect(WiFiRadioProbe.phyModeText(raw: 7) == "802.11be")
        #expect(WiFiRadioProbe.phyModeText(raw: 0) == nil)
        #expect(WiFiRadioProbe.securityText(raw: 0) == "Open")
        #expect(WiFiRadioProbe.securityText(raw: 4) == "WPA2 Personal")
        #expect(WiFiRadioProbe.securityText(raw: 9) == "WPA2 Enterprise")
        #expect(WiFiRadioProbe.securityText(raw: 11) == "WPA3 Personal")
        #expect(WiFiRadioProbe.securityText(raw: Int.max) == nil)
    }

    @Test func identityHiddenWithoutOptIn() {
        let probe = WiFiIdentityProbe(options: SensorOptions(showWiFiName: false))
        #expect(probe.discover().isEmpty)
        #expect(probe.sample().isEmpty)
    }
}
