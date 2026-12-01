import Foundation
import QalmCore

/// The Audio probe group. Every factory here is listed in `ProbeRegistry.all`.
/// `audio.nowPlaying` stays hidden: MediaRemote is not used (spec 6.4, it returns nothing for
/// third-party processes on macOS 26) and the Apple-event route needs a permission prompt.
enum AudioProbes {
    static let factories: [ProbeFactory] = [
        ProbeFactory(AudioProbe.self) { _ in AudioProbe() },
        ProbeFactory(CameraProbe.self) { _ in CameraProbe() },
    ]
}
