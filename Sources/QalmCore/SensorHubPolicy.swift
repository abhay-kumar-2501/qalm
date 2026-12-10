/// When the live sensor hub must run: the Island reads its volume, brightness, music and mic
/// signals from it, so it runs whenever the Island or Sensors is on.
public enum SensorHubPolicy {
    public static func shouldRun(islandOn: Bool, sensorsOn: Bool) -> Bool { islandOn || sensorsOn }
}
