import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// A fake process tree and LaunchServices for `IslandAppDirectory`.
/// Answers at once on the main thread (its directories run `.inline`).
final class FakeAppSystem: IslandAppSystem, @unchecked Sendable {
    var processes: [Int32: IslandRunningProcess] = [:]
    var parents: [Int32: Int32] = [:]
    var installed: [String: String] = [:]               // bundle ID → app path
    var infos: [String: IslandBundleInfo] = [:]         // path → Info.plist facts
    var running: [String: String] = [:]                 // bundle ID → localized name
    var browsers: Set<String> = []
    /// Core Audio's process list (nil: fall back to `audio.clients`).
    var audio: [IslandAudioProcess]?
    private(set) var processLookups = 0
    private var onTerminate: (@MainActor (Int32) -> Void)?

    func process(pid: Int32) -> IslandRunningProcess? {
        processLookups += 1
        return processes[pid]
    }
    func parentPID(of pid: Int32) -> Int32? { parents[pid] }
    func appPath(bundleID: String) -> String? { installed[bundleID] }
    func bundleInfo(atPath path: String) -> IslandBundleInfo? { infos[path] }
    func runningName(bundleID: String) -> String? { running[bundleID] }
    func isBrowser(appPath: String) -> Bool { browsers.contains(appPath) }
    func audioProcesses() -> [IslandAudioProcess]? { audio }
    var startTimes: [Int32: UInt64] = [:]
    func startTime(pid: Int32) -> UInt64? { startTimes[pid] }
    @MainActor func observeTermination(_ handler: @escaping @MainActor (Int32) -> Void) -> ObservationToken? {
        onTerminate = handler
        return ObservationToken {}
    }

    /// An app at `path` with process `pid`.
    func addApp(pid: Int32, bundleID: String, path: String, name: String?, category: String? = nil) {
        processes[pid] = IslandRunningProcess(pid: pid, bundleID: bundleID, bundlePath: path,
                                              executablePath: path + "/Contents/MacOS/x", localizedName: name)
        installed[bundleID] = path
        infos[path] = IslandBundleInfo(bundleID: bundleID, name: name, category: category)
    }

    @MainActor func terminate(_ pid: Int32) {
        processes.removeValue(forKey: pid)
        onTerminate?(pid)
    }
}

@MainActor @Suite struct IslandAppIdentityTests {
    let system = FakeAppSystem()

    func directory(capacity: Int = IslandAppDirectory.capacity) -> IslandAppDirectory {
        IslandAppDirectory(system: system, background: .inline, capacity: capacity)
    }

    /// No raw bundle ID ever reaches what the Island shows.
    func expectPresentable(_ text: String?, _ ids: [String], sourceLocation: SourceLocation = #_sourceLocation) {
        guard let text else { return }
        for id in ids { #expect(!text.contains(id), "\(text) shows \(id)", sourceLocation: sourceLocation) }
        #expect(!IslandAppDirectory.looksLikeBundleID(text), sourceLocation: sourceLocation)
    }

    @Test func aRandomUnknownAppGetsItsSystemNameAndIcon() throws {
        let id = "org.random-\(UUID().uuidString.prefix(8)).Studio"
        let path = NSHomeDirectory() + "/Applications/Ünïcode Stüdio.app"
        system.addApp(pid: 501, bundleID: id, path: path, name: "Ünïcode Stüdio")
        let identity = try #require(directory().identity(pid: 501, bundleID: id))
        #expect(identity.name == "Ünïcode Stüdio")
        #expect(identity.bundleID == id)
        #expect(identity.bundlePath == path)
        #expect(identity.key == id)
        #expect(identity.role == .other)
    }

    @Test func aHelperResolvesToTheAppThatContainsIt() throws {
        let app = "/Applications/Fake Browser.app"
        system.infos[app] = IslandBundleInfo(bundleID: "net.fake.browser", name: "Fake Browser")
        system.browsers = [app]
        let helper = app + "/Contents/Frameworks/Fake Framework.framework/Helpers/Fake Browser Helper (Renderer).app"
        system.processes[610] = IslandRunningProcess(pid: 610, bundleID: "net.fake.browser.helper.renderer", bundlePath: helper,
                                                     executablePath: helper + "/Contents/MacOS/Fake Browser Helper (Renderer)",
                                                     localizedName: "Fake Browser Helper (Renderer)")
        let identity = try #require(directory().identity(pid: 610, bundleID: "net.fake.browser.helper.renderer"))
        #expect(identity.name == "Fake Browser")
        #expect(identity.bundleID == "net.fake.browser")
        #expect(identity.bundlePath == app)
        #expect(identity.role == .browser)                  // from LaunchServices, not a list
    }

    @Test func anUnbundledHelperWalksUpItsParentsToTheApp() throws {
        system.processes[700] = IslandRunningProcess(pid: 700, executablePath: "/usr/local/libexec/fake-audiod")
        system.parents[700] = 699
        system.processes[699] = IslandRunningProcess(pid: 699, executablePath: "/bin/zsh")
        system.parents[699] = 650
        system.addApp(pid: 650, bundleID: "io.example.term", path: "/Applications/Utilities/Term.app", name: "Term")
        let identity = try #require(directory().identity(pid: 700, bundleID: nil))
        #expect(identity.name == "Term")
        #expect(identity.bundleID == "io.example.term")
    }

    @Test func anUnbundledProcessWithoutIconOrNameGetsItsCleanedExecutableName() throws {
        system.processes[800] = IslandRunningProcess(pid: 800, executablePath: "/opt/tools/bin/my-audio_tool")
        system.parents[800] = 1                              // launchd: no app above it
        let identity = try #require(directory().identity(pid: 800, bundleID: nil))
        #expect(identity.name == "My Audio Tool")
        #expect(identity.bundleID == nil)
        #expect(identity.bundlePath == nil)                  // the view draws `fallbackSymbol`
        #expect(IslandAppIdentity.fallbackSymbol == "app")
        #expect(identity.key == "pid.800")
        #expect(IslandMediaSource.bundleID(fromActivityID: IslandMediaSource.activityID(bundleID: identity.key)) == nil)
    }

    @Test func anAppWithoutANameUsesItsCleanedFileName() throws {
        let path = "/Volumes/External/odd-recorder.app"
        system.processes[810] = IslandRunningProcess(pid: 810, bundleID: nil, bundlePath: path, executablePath: nil, localizedName: nil)
        let identity = try #require(directory().identity(pid: 810, bundleID: nil))
        #expect(identity.name == "Odd Recorder")
        #expect(identity.bundlePath == path)
    }

    @Test func cleansNamesWithoutBreakingOtherScripts() {
        #expect(IslandAppDirectory.cleanedName("Slack Helper (Renderer)") == "Slack")
        #expect(IslandAppDirectory.cleanedName("recorder-helper") == "Recorder")
        #expect(IslandAppDirectory.cleanedName("ffmpeg") == "Ffmpeg")
        #expect(IslandAppDirectory.cleanedName("MixMaster.app") == "MixMaster")
        #expect(IslandAppDirectory.cleanedName("com.example.voice-notes") == "Voice Notes")
        #expect(IslandAppDirectory.cleanedName("مسجل الصوت") == "مسجل الصوت")    // RTL kept as is
        #expect(IslandAppDirectory.cleanedName("录音机") == "录音机")
        #expect(IslandAppDirectory.cleanedName("") == nil)
        #expect(IslandAppDirectory.presentable("com.example.App") == nil)
        #expect(IslandAppDirectory.presentable("zoom.us") == "zoom.us")
    }

    @Test func aNameThatIsABundleIDIsNeverShown() throws {
        system.running["com.unknown.widgetmaker"] = "com.unknown.widgetmaker"    // a bad localized name
        let identity = try #require(directory().identity(pid: nil, bundleID: "com.unknown.widgetmaker"))
        expectPresentable(identity.name, ["com.unknown.widgetmaker"])
        #expect(identity.name == "Widgetmaker")
    }

    @Test func theCacheIsCappedAndDroppedOnTermination() throws {
        let apps = directory(capacity: 4)
        for pid in Int32(1)...10 {
            system.addApp(pid: pid + 100, bundleID: "com.fake.app\(pid)", path: "/Applications/App\(pid).app", name: "App \(pid)")
            _ = apps.identity(pid: pid + 100, bundleID: nil)
        }
        #expect(apps.cachedCount == 4)
        let lookups = system.processLookups
        _ = apps.identity(pid: 110, bundleID: nil)           // cached: no system call
        #expect(system.processLookups == lookups)
        _ = apps.identity(pid: 101, bundleID: nil)           // evicted: resolved again
        #expect(system.processLookups > lookups)
        var terminated: [Int32] = []
        let token = apps.observeTermination { terminated.append($0) }
        system.terminate(110)
        #expect(terminated == [110])
        #expect(apps.cachedCount == 3)
        _ = token
    }

    @Test func aReusedPIDIsResolvedAgain() throws {
        let apps = directory()
        system.addApp(pid: 900, bundleID: "com.first.app", path: "/Applications/First.app", name: "First")
        system.startTimes[900] = 1
        #expect(apps.identity(pid: 900, bundleID: nil)?.name == "First")
        system.addApp(pid: 900, bundleID: "com.second.app", path: "/Applications/Second.app", name: "Second")
        system.startTimes[900] = 2                                // same PID, another process
        #expect(apps.identity(pid: 900, bundleID: nil)?.name == "Second")
    }

    @Test func pidsNoLongerListedLeaveTheCache() {
        let apps = directory()
        system.addApp(pid: 910, bundleID: "com.a.app", path: "/Applications/A.app", name: "A")
        system.addApp(pid: 911, bundleID: "com.b.app", path: "/Applications/B.app", name: "B")
        system.audio = [IslandAudioProcess(pid: 910, input: true, output: false),
                        IslandAudioProcess(pid: 911, input: true, output: false)]
        for p in apps.audioProcesses(clients: nil, date: Date(timeIntervalSinceReferenceDate: 1)) {
            _ = apps.identity(pid: p.pid, bundleID: nil)
        }
        #expect(apps.cachedCount == 2)
        system.audio = [IslandAudioProcess(pid: 911, input: true, output: false)]
        _ = apps.audioProcesses(clients: nil, date: Date(timeIntervalSinceReferenceDate: 2))
        #expect(apps.cachedCount == 1)
        let lookups = system.processLookups
        _ = apps.audioProcesses(clients: nil, date: Date(timeIntervalSinceReferenceDate: 2))   // same batch: no re-read
        #expect(system.processLookups == lookups)
    }

    @Test func daemonsAreMacOSAndFaceTimesDaemonIsFaceTime() throws {
        system.processes[920] = IslandRunningProcess(pid: 920, executablePath: "/usr/libexec/corespeechd")
        system.processes[921] = IslandRunningProcess(pid: 921, executablePath: "/System/Library/PrivateFrameworks/AVConference.framework/avconferenced")
        system.installed["com.apple.FaceTime"] = "/System/Applications/FaceTime.app"
        system.infos["/System/Applications/FaceTime.app"] = IslandBundleInfo(bundleID: "com.apple.FaceTime", name: "FaceTime")
        let apps = directory()
        let daemon = try #require(apps.identity(pid: 920, bundleID: nil))
        #expect(daemon.name == "macOS")
        #expect(daemon.isSystem)
        #expect(daemon.bundlePath == nil && daemon.bundleID == nil)
        #expect(try #require(apps.identity(pid: 921, bundleID: nil)).name == "FaceTime")
        // A tool in /usr/local is the user's, not macOS's.
        system.processes[922] = IslandRunningProcess(pid: 922, executablePath: "/usr/local/bin/sox")
        #expect(try #require(apps.identity(pid: 922, bundleID: nil)).name == "Sox")
    }

    @Test func parsesTheProcessesText() {
        let parsed = IslandAudioProcess.parse("us.example.meet [4412] (in, out) · - [881] (in) · com.x.y (out)")
        #expect(parsed == [IslandAudioProcess(pid: 4412, bundleID: "us.example.meet", input: true, output: true),
                           IslandAudioProcess(pid: 881, bundleID: nil, input: true, output: false),
                           IslandAudioProcess(pid: nil, bundleID: "com.x.y", input: false, output: true)])
        #expect(IslandAudioProcess.parse("None").isEmpty)
    }
}

/// The microphone, camera and calls name their app through the resolver.
@MainActor @Suite struct IslandPrivacyAppTests {
    let system = FakeAppSystem()
    let hub = FakeSensorHub(catalog: islandDescriptors())
    let scheduler = ManualScheduler()
    let log: ActivityLog
    let sources: IslandSystemSources
    let clock = Clock()

    @MainActor final class Clock { var now = Date(timeIntervalSinceReferenceDate: 1_000) }

    init() {
        let clock = clock
        log = ActivityLog(scheduler: scheduler)
        sources = IslandSystemSources(environment: .init(hub: hub, activities: log.center, verbs: VerbRegistry(),
                                                         appName: { $0 }, ownBundleID: "dev.qalm.app",
                                                         apps: IslandAppDirectory(system: system, background: .inline), now: { clock.now },
                                                         ownPID: 40))
        system.addApp(pid: 20, bundleID: "org.fake-\(UUID().uuidString.prefix(6)).meet", path: "/Applications/Meetly.app", name: "Meetly")
        system.addApp(pid: 30, bundleID: "net.voice.notes", path: "/Applications/Notes Vocales.app", name: "Notes vocales")
        system.addApp(pid: 40, bundleID: "dev.qalm.app", path: "/Applications/qalm.app", name: "qalm")
        system.addApp(pid: 50, bundleID: "com.example.booth", path: "/Applications/Booth.app", name: "Booth")
        system.processes[60] = IslandRunningProcess(pid: 60, executablePath: "/System/Library/PrivateFrameworks/CoreSpeech.framework/corespeechd")
        system.parents[60] = 1
        hub.publish([MetricReading(id: "audio.input.inUse", value: .flag(false)),
                     MetricReading(id: "camera.inUse", value: .flag(false))])
        sources.update(enabled: [.privacy], needsFocusState: false)
    }

    /// Core Audio's process list changes; the probe's `audio.clients` change is the trigger.
    func audio(_ text: String) -> MetricReading {
        system.audio = IslandAudioProcess.parse(text)
        return MetricReading(id: "audio.clients", value: .text(text))
    }

    func on(mic: Bool = true, camera: Bool, _ processes: String) {
        hub.publish([MetricReading(id: "audio.input.inUse", value: .flag(mic)),
                     MetricReading(id: "camera.inUse", value: .flag(camera)), audio(processes)])
    }

    func expectNoBundleIDs(_ activity: Activity, sourceLocation: SourceLocation = #_sourceLocation) {
        let texts = [activity.title, activity.subtitle ?? ""] + activity.rows.map(\.value)
        for text in texts {
            for id in system.installed.keys { #expect(!text.contains(id), sourceLocation: sourceLocation) }
        }
    }

    var current: Set<String> { Set(log.center.current.map(\.id)) }

    @Test func twoAppsShowTheMostRecentPlusOne() throws {
        on(camera: false, "- [30] (in) · dev.qalm.app [40] (in)")
        #expect(try #require(log.posts("privacy.mic").last).subtitle == "Notes vocales")
        hub.publish([audio("- [20] (in, out) · - [30] (in)")])
        let mic = try #require(log.posts("privacy.mic").last)
        #expect(mic.subtitle == "\u{2068}Meetly\u{2069} +1")          // most recent first, name isolated
        #expect(mic.rows.first?.value == "Meetly, Notes vocales")
        #expect(IslandAppPresence.identity(forActivityID: "privacy.mic")?.name == "Meetly")
        expectNoBundleIDs(mic)
    }

    @Test func aTwoWayAppWithTheCameraIsACallWithItsStart() throws {
        let original = IslandAppIcon.resolver, originalRunner = IslandAppIcon.runner
        defer { IslandAppIcon.resolver = original; IslandAppIcon.runner = originalRunner; IslandAppIcon.reset() }
        IslandAppIcon.reset()
        IslandAppIcon.resolver = { _ in .init(image: NSImage(size: NSSize(width: 4, height: 4))) }
        IslandAppIcon.runner = { work, done in done(work()) }          // inline: no thread, no real LaunchServices
        on(camera: true, "- [20] (in, out)")
        let call = try #require(log.posts("privacy.call").last)
        let start = clock.now
        #expect(call.readout == .stopwatch(since: start))       // the view counts up
        #expect(call.title == "Meetly")
        #expect(call.lifetime == .ongoing)
        #expect(log.posts("privacy.call.started").count == 1)
        #expect(!current.contains("privacy.mic") && !current.contains("privacy.camera"))
        #expect(IslandAppPresence.identity(forActivityID: "privacy.call")?.bundlePath == "/Applications/Meetly.app")
        // The icon comes from the off-main lookup keyed by the bundle path (stubbed: nothing real).
        #expect(IslandAppPresence.iconState(forActivityID: "privacy.call")?.isLoading == false)
        #expect(IslandAppPresence.icon(forActivityID: "privacy.call") != nil)
        expectNoBundleIDs(call)
        #expect(IslandRanking.rank(of: call).rank == IslandRanking.rank(of: islandActivity("privacy.mic", .privacy, .ongoing)).rank)
    }

    @Test func videoOffAndOnKeepsTheCallAndItsStart() throws {
        on(camera: true, "- [20] (in, out)")
        let start = clock.now
        clock.now += 120
        hub.publish("camera.inUse", .flag(false))               // video off
        #expect(current.contains("privacy.call"))
        #expect(!current.contains("privacy.camera"))
        clock.now += 60
        hub.publish("camera.inUse", .flag(true))                // and on again
        #expect(log.posts("privacy.call").allSatisfy { $0.readout == .stopwatch(since: start) })
        #expect(log.posts("privacy.call.started").count == 1)    // no repeat notice
        #expect(!log.ended.contains("privacy.call"))
    }

    @Test func dictationJoiningAndLeavingKeepsTheCall() throws {
        on(camera: true, "- [20] (in, out)")
        let start = clock.now
        clock.now += 30
        hub.publish([audio("- [20] (in, out) · - [60] (in)")])   // dictation (a macOS daemon) joins
        #expect(current.contains("privacy.call"))
        #expect(log.posts("privacy.mic").last?.subtitle == "macOS")
        hub.publish([audio("- [20] (in, out)")])                 // and leaves
        #expect(current.contains("privacy.call") && !current.contains("privacy.mic"))
        #expect(log.posts("privacy.call").allSatisfy { $0.readout == .stopwatch(since: start) })
        #expect(!log.ended.contains("privacy.call"))
        hub.publish([audio("- [30] (in)")])                      // the call's app lets go of the mic
        #expect(log.ended.contains("privacy.call"))
    }

    @Test func aRecorderWhileAnotherAppUsesTheCameraIsNoCall() {
        on(camera: true, "- [30] (in) · - [50] (out)")          // Notes records, Booth shows the camera
        #expect(log.posts("privacy.call").isEmpty)
        #expect(current.isSuperset(of: ["privacy.mic", "privacy.camera"]))
    }

    @Test func aDaemonIsMacOSAndNeverACall() throws {
        on(camera: true, "- [60] (in, out)")
        #expect(log.posts("privacy.call").isEmpty)
        let mic = try #require(log.posts("privacy.mic").last)
        #expect(mic.subtitle == "macOS")
        #expect(IslandAppPresence.icon(forActivityID: "privacy.mic") == nil)    // no app icon
        #expect(!(mic.subtitle ?? "").localizedCaseInsensitiveContains("corespeechd"))
    }

    @Test func aProcessQalmStartedStillShows() throws {
        system.processes[41] = IslandRunningProcess(pid: 41, executablePath: "/usr/local/bin/rec")
        system.parents[41] = 40                                  // a child of qalm
        on(camera: false, "- [41] (in) · dev.qalm.app [40] (in)")
        #expect(try #require(log.posts("privacy.mic").last).subtitle == "qalm")
    }

    @Test func anAppThatQuitsEndsItsActivity() throws {
        on(camera: true, "- [20] (in, out)")
        #expect(log.posts("privacy.call").count == 1)
        system.terminate(20)                                     // Core Audio has not caught up yet
        #expect(log.ended.contains("privacy.call"))
        #expect(IslandAppPresence.identity(forActivityID: "privacy.call") == nil)
        #expect(!current.contains("privacy.mic"))
        hub.publish([audio("None"), MetricReading(id: "audio.input.inUse", value: .flag(false))])
        #expect(!current.contains("privacy.mic") && !current.contains("privacy.call"))
    }

    @Test func anExpiredStartNoticeLeavesNoIdentity() {
        on(camera: false, "- [30] (in)")
        #expect(IslandAppPresence.identity(forActivityID: "privacy.mic.started", now: clock.now) != nil)
        #expect(IslandAppPresence.identity(forActivityID: "privacy.mic.started", now: clock.now + 10) == nil)
    }

    @Test func anUnreadableProcessListFallsBackToTheClients() throws {
        system.audio = nil
        hub.publish([MetricReading(id: "audio.input.inUse", value: .flag(true)),
                     MetricReading(id: "audio.clients", value: .text("net.voice.notes (in)"))])
        #expect(try #require(log.posts("privacy.mic").last).subtitle == "Notes vocales")
    }
}

/// Now Playing is generic: any app whose bundle says its sound is the point.
@MainActor @Suite struct IslandMediaAppTests {
    let system = FakeAppSystem()
    let scheduler = ManualScheduler()
    let hub = FakeSensorHub(catalog: islandDescriptors())
    let log: ActivityLog
    let sources: IslandSystemSources

    init() {
        log = ActivityLog(scheduler: scheduler)
        sources = IslandSystemSources(environment: .init(hub: hub, activities: log.center, verbs: VerbRegistry(),
                                                         appName: { $0 }, scheduler: scheduler, ownBundleID: "dev.qalm.app",
                                                         apps: IslandAppDirectory(system: system, background: .inline)))
        sources.update(enabled: [.nowPlaying], needsFocusState: false)
    }

    var shown: [Activity] { log.posted.filter { $0.id.hasPrefix("media.nowPlaying") } }

    /// Core Audio's process list changes; the probe's `audio.clients` change is the trigger.
    func audio(_ text: String) -> MetricReading {
        system.audio = IslandAudioProcess.parse(text)
        return MetricReading(id: "audio.clients", value: .text(text))
    }

    @Test func anUnknownPlayerShowsWithItsNameAndIcon() throws {
        let id = "xyz.indie-\(UUID().uuidString.prefix(6)).tunes"
        system.addApp(pid: 90, bundleID: id, path: "/Users/me/Applications/Tunes Box.app", name: "Tunes Box",
                      category: "public.app-category.music")
        hub.publish([audio("\(id) [90] (out)")])
        scheduler.advance(by: 1)
        let activity = try #require(shown.last)
        #expect(activity.title == "Tunes Box")
        #expect(activity.subtitle == nil)
        #expect(IslandMediaSource.bundleID(fromActivityID: activity.id) == id)
        #expect(IslandAppPresence.identity(forActivityID: activity.id)?.bundlePath == "/Users/me/Applications/Tunes Box.app")
    }

    @Test func anAppWithoutAMediaRoleNeverReadsPlaying() {
        system.addApp(pid: 91, bundleID: "com.example.editor", path: "/Applications/Editor.app", name: "Editor",
                      category: "public.app-category.developer-tools")
        hub.publish([audio("com.example.editor [91] (out)")])
        scheduler.advance(by: 30)
        #expect(shown.isEmpty)
    }
}
