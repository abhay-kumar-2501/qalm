import Testing
import Foundation
@testable import QalmSensors

@Suite struct AudioListenerLifecycleTests {
    /// Installing and removing the CoreAudio, CoreMediaIO and Bluetooth listeners repeatedly
    /// must neither crash nor leave a probe unable to start again.
    @Test func startStopRepeatedly() {
        let probes: [any SensorProbe] = [AudioProbe(), CameraProbe(), BluetoothConnectProbe()]
        for probe in probes {
            _ = probe.discover()
            for _ in 0..<3 {
                probe.startEvents { _ in }
                probe.stopEvents()
            }
            probe.stopEvents()   // stop without start is harmless
        }
    }
}
