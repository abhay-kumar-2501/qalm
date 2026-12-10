import Foundation

/// Audio devices qalm never lists or offers: its own level meter (the Island's live waveform
/// reads the playing app's sound through a private aggregate device) and devices macOS marks
/// hidden. Picking either would route sound to a device that disappears. One rule for the
/// sensor readout and the Controls lists.
public enum OwnAudioDevices {
    /// The UID prefix of qalm's level-meter aggregate device (the Island's
    /// `CoreAudioTapSession.aggregateUIDPrefix` must match it).
    public static let levelMeterUIDPrefix = "dev.qalm.levelmeter."

    /// True for qalm's own level meter.
    public static func isLevelMeter(uid: String?) -> Bool {
        uid?.hasPrefix(levelMeterUIDPrefix) ?? false
    }

    /// True when a device must stay out of every list: qalm's own level meter, or a device whose
    /// `kAudioDevicePropertyIsHidden` is set.
    public static func isExcluded(uid: String?, hidden: Bool) -> Bool {
        hidden || isLevelMeter(uid: uid)
    }
}
