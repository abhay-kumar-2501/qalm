import Foundation
import QalmCore
import Testing
@testable import QalmSensors

/// CLI parsers, fed with output captured on the target Mac (macOS 26.5.2) plus the variants the
/// tools print in other states.
struct SecurityProbeTests {
    @Test func sip() {
        #expect(SecurityParsers.sip("System Integrity Protection status: enabled.\n") == "Enabled")
        #expect(SecurityParsers.sip("System Integrity Protection status: disabled.") == "Disabled")
        #expect(SecurityParsers.sip("System Integrity Protection status: unknown (Custom Configuration).\nConfiguration:\n\tApple Internal: disabled") == "Custom configuration")
        #expect(SecurityParsers.sip("System Integrity Protection status: enabled (Custom Configuration).") == "Enabled (custom configuration)")
        #expect(SecurityParsers.sip("") == nil)
    }

    @Test func fileVault() {
        #expect(SecurityParsers.fileVault("FileVault is On.\n") == "On")
        #expect(SecurityParsers.fileVault("FileVault is Off.\n") == "Off")
        #expect(SecurityParsers.fileVault("FileVault is On.\nEncryption in progress: Percent completed = 11") == "On (encryption in progress)")
        #expect(SecurityParsers.fileVault("fdesetup: something else") == nil)
    }

    @Test func gatekeeper() {
        #expect(SecurityParsers.gatekeeper("assessments enabled\n") == "Enabled")
        #expect(SecurityParsers.gatekeeper("assessments disabled\n") == "Disabled")
        #expect(SecurityParsers.gatekeeper("garbage") == nil)
    }

    @Test func timeMachine() {
        #expect(SecurityParsers.timeMachine("tmutil: No destinations configured.\n") == "Not configured")
        let one = """
        ====================================================
        Name          : Backup Disk
        Kind          : Local
        Mount Point   : /Volumes/Backup Disk
        ID            : 00000000-0000-0000-0000-000000000000
        """
        #expect(SecurityParsers.timeMachine(one) == "1 destination")
        #expect(SecurityParsers.timeMachine(one + "\n====\nName : Second\nKind : Network") == "2 destinations")
        #expect(SecurityParsers.timeMachine("") == nil)
    }

    @Test func firewall() {
        #expect(SecurityParsers.firewall("Firewall is disabled. (State = 0)\n") == "Off")
        #expect(SecurityParsers.firewall("Firewall is enabled. (State = 1)\n") == "On")
        #expect(SecurityParsers.firewall("Firewall is blocking all non-essential incoming connections. (State = 2)") == "On (block all incoming)")
        #expect(SecurityParsers.firewall("usage: socketfilterfw") == nil)
        #expect(SecurityParsers.stealth("Firewall stealth mode is off\n") == "Off")
        #expect(SecurityParsers.stealth("Firewall stealth mode is on\n") == "On")
        #expect(SecurityParsers.stealth("nothing") == nil)
    }

    @Test func xprotect() {
        #expect(SecurityParsers.xprotect(["CFBundleShortVersionString": "5377", "CFBundleVersion": "1"]) == "Version 5377")
        #expect(SecurityParsers.xprotect(["CFBundleVersion": "1"]) == nil)
    }

    @Test func secureBoot() {
        let json = #"{"SPiBridgeDataType":[{"ibridge_secure_boot":"Full Security","ibridge_sb_sip":"Enabled"}]}"#
        #expect(SecurityParsers.secureBoot(json) == "Full Security")
        #expect(SecurityParsers.secureBoot(#"{"SPiBridgeDataType":[]}"#) == nil)
        #expect(SecurityParsers.secureBoot("not json") == nil)
    }

    @Test func appGrantsText() {
        let text = SecurityAppGrantsProbe.format(accessibility: .granted, screenRecording: .notGranted,
                                                 calendar: .notAsked, location: .denied, bluetooth: .restricted)
        #expect(text == "Accessibility: Granted · Screen Recording: Not granted · Calendar: Not asked · Location: Denied · Bluetooth: Restricted")
    }

    @Test func cliProbesUseTheSlowBudget() {
        let probes: [any SensorProbe] = [SecuritySIPProbe(), SecurityFileVaultProbe(), SecurityGatekeeperProbe(),
                                         SecurityTimeMachineProbe(), SecurityFirewallProbe(), SecuritySecureBootProbe()]
        for p in probes { #expect(p.budget == 3 && p.minimumInterval == 600) }
        for p in SecurityProbes.factories { #expect(!p.isUndocumented || p.id == "security.cli.xprotect") }
    }
}
