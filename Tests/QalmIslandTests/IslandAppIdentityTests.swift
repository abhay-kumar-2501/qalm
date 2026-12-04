import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// A fake process tree and LaunchServices for `IslandAppDirectory`.
@MainActor final class FakeAppSystem: IslandAppSystem {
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
    func observeTermination(_ handler: @escaping @MainActor (Int32) -> Void) -> ObservationToken? {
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

    func terminate(_ pid: Int32) {
        processes.removeValue(forKey: pid)
        onTerminate?(pid)
    }
}

@MainActor @Suite struct IslandAppIdentityTests {
    let system = FakeAppSystem()

    func directory(capacity: Int = IslandAppDirectory.capacity) -> IslandAppDirectory {
        IslandAppDirectory(system: system, capacity: capacity)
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
    let log = ActivityLog()
    let sources: IslandSystemSources
    let clock = Clock()

    @MainActor final class Clock { var now = Date(timeIntervalSinceReferenceDate: 1_000) }

    init() {
        let clock = clock
        sources = IslandSystemSources(environment: .init(hub: hub, activities: log.center, verbs: VerbRegistry(),
                                                         appName: { $0 }, ownBundleID: "dev.qalm.app",
                                                         apps: IslandAppDirectory(system: system), now: { clock.now }))
        system.addApp(pid: 20, bundleID: "org.fake-\(UUID().uuidString.prefix(6)).meet", path: "/Applications/Meetly.app", name: "Meetly")
        system.addApp(pid: 30, bundleID: "net.voice.notes", path: "/Applications/Notes Vocales.app", name: "Notes vocales")
        system.addApp(pid: 40, bundleID: "dev.qalm.app", path: "/Applications/qalm.app", name: "qalm")
        hub.publish([MetricReading(id: "audio.input.inUse", value: .flag(false)),
                     MetricReading(id: "camera.inUse", value: .flag(false))])
        sources.update(enabled: [.privacy], needsFocusState: false)
    }

    /// Core Audio's process list changes; the probe's `audio.clients` change is the trigger.
    func audio(_ text: String) -> MetricReading {
        system.audio = IslandAudioProcess.parse(text)
        return MetricReading(id: "audio.clients", value: .text(text))
    }

    func expectNoBundleIDs(_ activity: Activity, sourceLocation: SourceLocation = #_sourceLocation) {
        let texts = [activity.title, activity.subtitle ?? ""] + activity.rows.map(\.value)
        for text in texts {
            for id in system.installed.keys { #expect(!text.contains(id), sourceLocation: sourceLocation) }
        }
    }

    @Test func twoAppsShowTheMostRecentPlusOne() throws {
        hub.publish([MetricReading(id: "audio.input.inUse", value: .flag(true)),
                     audio("- [30] (in) · dev.qalm.app [40] (in)")])
        #expect(try #require(log.posts("privacy.mic").last).subtitle == "Notes vocales")
        hub.publish([audio("- [20] (in, out) · - [30] (in)")])
        let mic = try #require(log.posts("privacy.mic").last)
        #expect(mic.subtitle == "Meetly +1")                     // most recent first
        #expect(mic.rows.first?.value == "Meetly, Notes vocales")
        #expect(IslandAppPresence.identity(forActivityID: "privacy.mic")?.name == "Meetly")
        expectNoBundleIDs(mic)
    }

    @Test func micAndCameraInOneAppIsACallWithItsStart() throws {
        hub.publish([MetricReading(id: "audio.input.inUse", value: .flag(true)),
                     MetricReading(id: "camera.inUse", value: .flag(true)),
                     audio("- [20] (in, out)")])
        let call = try #require(log.posts("privacy.call").last)
        let start = clock.now
        #expect(call.readout == .stopwatch(since: start))       // the view counts up
        #expect(call.title == "Meetly")
        #expect(call.lifetime == .ongoing)
        #expect(log.posts("privacy.call.started").count == 1)
        #expect(!log.center.current.contains { $0.id == "privacy.mic" || $0.id == "privacy.camera" })
        #expect(IslandAppPresence.identity(forActivityID: "privacy.call")?.bundlePath == "/Applications/Meetly.app")
        expectNoBundleIDs(call)
        clock.now += 60
        hub.publish([audio("- [20] (in, out) · dev.qalm.app [40] (in)")])
        #expect(log.posts("privacy.call").last?.readout == .stopwatch(since: start))   // same call
        #expect(IslandRanking.rank(of: call).rank == IslandRanking.rank(of: islandActivity("privacy.mic", .privacy, .ongoing)).rank)
    }

    @Test func aSecondMicAppIsNoLongerOneCall() throws {
        hub.publish([MetricReading(id: "audio.input.inUse", value: .flag(true)),
                     MetricReading(id: "camera.inUse", value: .flag(true)),
                     audio("- [20] (in)")])
        #expect(log.posts("privacy.call").count == 1)
        hub.publish([audio("- [20] (in) · - [30] (in)")])
        #expect(log.ended.contains("privacy.call"))
        #expect(log.posts("privacy.mic").last?.subtitle == "Notes vocales +1")
        #expect(log.center.current.contains { $0.id == "privacy.camera" })   // never attributed alone
    }

    @Test func anAppThatQuitsEndsItsActivity() throws {
        hub.publish([MetricReading(id: "audio.input.inUse", value: .flag(true)),
                     MetricReading(id: "camera.inUse", value: .flag(true)),
                     audio("- [20] (in, out)")])
        #expect(log.posts("privacy.call").count == 1)
        system.terminate(20)                                     // Core Audio has not caught up yet
        #expect(log.ended.contains("privacy.call"))
        #expect(IslandAppPresence.identity(forActivityID: "privacy.call") == nil)
        #expect(!log.center.current.contains { $0.id == "privacy.mic" })
        hub.publish([audio("None"),   // and then it does
                     MetricReading(id: "audio.input.inUse", value: .flag(false))])
        #expect(!log.center.current.contains { $0.id == "privacy.mic" || $0.id == "privacy.call" })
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
                                                         apps: IslandAppDirectory(system: system)))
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
