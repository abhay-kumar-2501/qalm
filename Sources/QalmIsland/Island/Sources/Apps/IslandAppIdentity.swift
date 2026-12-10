import AppKit
import QalmCore

/// Which app is behind an audio process (the microphone's users, the app playing sound), for
/// ANY app: the name and icon always come from the system, never from a list of known apps.
///
/// - A process resolves to the outermost `.app` that contains its bundle or executable (a
///   Chromium/Electron `… Helper (Renderer).app`, an XPC service inside an app), else up its
///   parent chain to the first process inside an app (a command-line tool started from a
///   terminal), else to itself (an unbundled process: its cleaned executable name).
/// - The name is the running app's localized name, else the bundle's localized display name,
///   else the cleaned file name. A raw bundle ID is never a name.
/// - Identities are cached by PID (LRU, `capacity`) and dropped when the app terminates.
struct IslandAppIdentity: Equatable, Sendable {
    /// What the sound is to the user, from system signals (category, default-browser role);
    /// a small known-app table only adds to it.
    enum MediaRole: Sendable, Equatable { case player, browser, other }

    /// Stable key: the app's bundle ID, else its bundle path, else `pid.<n>`.
    let key: String
    /// The app's bundle ID (for `IslandAppIcon`), nil for an unbundled process.
    let bundleID: String?
    /// The outermost `.app` (for `NSWorkspace.icon(forFile:)`), nil when there is none.
    let bundlePath: String?
    /// Localized, presentable name. Never a raw bundle ID.
    let name: String
    var role: MediaRole = .other
    /// A macOS background process (dictation, a system daemon): shown as "macOS", no app icon,
    /// never a call.
    var isSystem = false

    /// The glyph a view draws when there is no app icon.
    static let fallbackSymbol = "app"

    /// What every macOS daemon outside an app reads as.
    static let system = IslandAppIdentity(key: "system.macos", bundleID: nil, bundlePath: nil, name: "macOS",
                                          isSystem: true)
}

/// One running process as the system reports it.
struct IslandRunningProcess: Equatable, Sendable {
    var pid: Int32
    var bundleID: String?
    var bundlePath: String?
    var executablePath: String?
    var localizedName: String?
}

/// A bundle's Info.plist facts.
struct IslandBundleInfo: Equatable, Sendable {
    var bundleID: String?
    /// Localized display name (CFBundleDisplayName, CFBundleName).
    var name: String?
    /// LSApplicationCategoryType.
    var category: String?
}

/// The system calls behind `IslandAppDirectory` (a seam: tests use a fake process tree).
@MainActor protocol IslandAppSystem: AnyObject {
    func process(pid: Int32) -> IslandRunningProcess?
    func parentPID(of pid: Int32) -> Int32?
    /// The installed app with this bundle ID (LaunchServices), if any.
    func appPath(bundleID: String) -> String?
    func bundleInfo(atPath path: String) -> IslandBundleInfo?
    /// A running app's localized name.
    func runningName(bundleID: String) -> String?
    /// Whether the app at `path` is a web browser: it opens http and https and views HTML.
    func isBrowser(appPath: String) -> Bool
    /// A process's start time (`kinfo_proc.p_starttime`, µs), to tell a reused PID apart.
    func startTime(pid: Int32) -> UInt64?
    /// Every process with audio running now, with its PID (Core Audio's process objects:
    /// `kAudioHardwarePropertyProcessObjectList`, `kAudioProcessPropertyPID` / `BundleID` /
    /// `IsRunningInput` / `IsRunningOutput`). Read only when `audio.clients` changes. nil when
    /// the list cannot be read: callers fall back to `audio.clients` (bundle IDs only).
    func audioProcesses() -> [IslandAudioProcess]?
    /// Calls `handler` with the PID of each app that terminates.
    func observeTermination(_ handler: @escaping @MainActor (Int32) -> Void) -> ObservationToken?
}

/// Resolves processes to apps, with a capped LRU cache by PID.
@MainActor final class IslandAppDirectory {
    static let capacity = 64
    /// Parent hops tried before giving up (a helper's app is one or two up).
    static let maxParentHops = 8
    /// WebKit's shared processes (GPU, WebContent) serve every WebKit app: no one app.
    nonisolated static let webKitPrefix = "com.apple.WebKit."

    private let system: any IslandAppSystem
    private let capacity: Int
    private var byPID: [Int32: (identity: IslandAppIdentity, start: UInt64?)] = [:]
    /// Media role by app path (LaunchServices and Info.plist reads are done once per app).
    private var roleByPath: [String: IslandAppIdentity.MediaRole] = [:]
    /// The last Core Audio read and the `audio.clients` reading it answered (one read per batch,
    /// shared by every source).
    private var lastRead: (stamp: String, processes: [IslandAudioProcess])?
    private var byBundleID: [String: IslandAppIdentity] = [:]
    private var order: [Int32] = []
    private var bundleOrder: [String] = []
    private var terminationToken: ObservationToken?
    private var listeners: [Int: @MainActor (Int32) -> Void] = [:]
    private var nextListener = 0

    init(system: any IslandAppSystem, capacity: Int = IslandAppDirectory.capacity) {
        self.system = system
        self.capacity = max(1, capacity)
        terminationToken = system.observeTermination { [weak self] pid in self?.terminated(pid) }
    }

    /// Identities cached now (PID and bundle-ID entries).
    var cachedCount: Int { byPID.count + byBundleID.count }

    /// Called with the PID of an app that terminated (after its cache entry is gone).
    func observeTermination(_ handler: @escaping @MainActor (Int32) -> Void) -> ObservationToken {
        let id = nextListener
        nextListener += 1
        listeners[id] = handler
        return ObservationToken { [weak self] in
            Task { @MainActor [weak self] in self?.listeners.removeValue(forKey: id) }
        }
    }

    /// The audio processes now (see `IslandAppSystem.audioProcesses`), else those `clients`
    /// lists (no PIDs). Core Audio is read once per `clients` reading (`date`), whichever source
    /// asks first; PIDs no longer listed leave the cache.
    func audioProcesses(clients: MetricValue?, date: Date?) -> [IslandAudioProcess] {
        let stamp = "\(date?.timeIntervalSinceReferenceDate ?? -1)|\(SensorValues.text(clients) ?? "")"
        if let lastRead, lastRead.stamp == stamp { return lastRead.processes }
        let processes: [IslandAudioProcess]
        if let live = system.audioProcesses() {
            processes = live
            let listed = Set(live.compactMap(\.pid))
            for pid in byPID.keys where !listed.contains(pid) { byPID.removeValue(forKey: pid) }
            order.removeAll { !listed.contains($0) }
        } else {
            processes = IslandAudioProcess.parse(clients: clients)
        }
        lastRead = (stamp, processes)
        return processes
    }

    /// The app behind a process: by PID when known, else by its bundle ID. nil only without either.
    func identity(pid: Int32?, bundleID: String?) -> IslandAppIdentity? {
        let bundleID = bundleID.flatMap { $0.isEmpty ? nil : $0 }
        if let bundleID, bundleID.hasPrefix(Self.webKitPrefix) { return Self.webIdentity(bundleID) }
        if let pid, pid > 0 {
            let start = system.startTime(pid: pid)
            if let hit = byPID[pid], hit.start == nil || start == nil || hit.start == start {
                touch(pid)
                return hit.identity
            }
            // A miss, or the PID now belongs to another process (reused): resolve afresh.
            order.removeAll { $0 == pid }
            let resolved = resolve(pid: pid, hint: bundleID)
            store(resolved, pid: pid, start: start)
            return resolved
        }
        guard let bundleID else { return nil }
        if let hit = byBundleID[bundleID] {
            bundleOrder.removeAll { $0 == bundleID }
            bundleOrder.append(bundleID)
            return hit
        }
        let resolved = resolve(bundleID: bundleID)
        byBundleID[bundleID] = resolved
        bundleOrder.append(bundleID)
        while bundleOrder.count > capacity { byBundleID.removeValue(forKey: bundleOrder.removeFirst()) }
        return resolved
    }

    func terminated(_ pid: Int32) {
        byPID.removeValue(forKey: pid)
        order.removeAll { $0 == pid }
        for handler in listeners.values { handler(pid) }
    }

    // MARK: Resolution

    private func resolve(pid: Int32, hint: String?) -> IslandAppIdentity {
        var current = pid
        var first: IslandRunningProcess?
        for _ in 0...Self.maxParentHops {
            guard let process = system.process(pid: current) else { break }
            if first == nil { first = process }
            if let id = process.bundleID, id.hasPrefix(Self.webKitPrefix) { return Self.webIdentity(id) }
            for path in [process.bundlePath, process.executablePath].compactMap({ $0 }) {
                if let app = Self.outermostApp(path) {
                    let own = app == process.bundlePath ? process.localizedName : nil
                    return identity(appPath: app, runningName: own)
                }
            }
            guard let parent = system.parentPID(of: current), parent > 1, parent != current else { break }
            current = parent
        }
        // No app above it. FaceTime's call daemon reads as FaceTime (polish); other macOS daemons
        // (dictation, the call stack) read as "macOS", never as their executable's name.
        let file = first?.executablePath ?? first?.bundlePath
        if let file {
            let base = (file as NSString).lastPathComponent
            if let alias = Self.systemAliases[base], system.appPath(bundleID: alias) != nil { return resolve(bundleID: alias) }
            if Self.isSystemPath(file) { return .system }
        }
        if let id = hint ?? first?.bundleID, system.appPath(bundleID: id) != nil || system.appPath(bundleID: IslandMediaSource.owningApp(id)) != nil {
            return resolve(bundleID: id)
        }
        let name = Self.presentable(first?.localizedName)
            ?? file.flatMap { Self.cleanedName(($0 as NSString).lastPathComponent) }
            ?? (hint ?? first?.bundleID).flatMap { Self.cleanedName($0) }
            ?? "App"
        let bundleID = hint ?? first?.bundleID
        return IslandAppIdentity(key: bundleID ?? "pid.\(pid)", bundleID: bundleID, bundlePath: nil, name: name,
                                 role: Self.knownRole(bundleID))
    }

    private func resolve(bundleID raw: String) -> IslandAppIdentity {
        let owner = IslandMediaSource.owningApp(raw)
        for candidate in Set([raw, owner]).sorted(by: { $0.count > $1.count }) {
            if let path = system.appPath(bundleID: candidate), let app = Self.outermostApp(path) ?? Optional(path) {
                return identity(appPath: app, runningName: nil)
            }
        }
        guard let name = Self.presentable(system.runningName(bundleID: owner)) else {
            if raw.hasPrefix("com.apple.") { return .system }       // a macOS process with no app
            return IslandAppIdentity(key: owner, bundleID: owner, bundlePath: nil, name: Self.cleanedName(owner) ?? "App",
                                     role: Self.knownRole(owner))
        }
        return IslandAppIdentity(key: owner, bundleID: owner, bundlePath: nil, name: name, role: Self.knownRole(owner))
    }

    private func identity(appPath: String, runningName: String?) -> IslandAppIdentity {
        let info = system.bundleInfo(atPath: appPath)
        let bundleID = info?.bundleID
        let name = Self.presentable(runningName)
            ?? bundleID.flatMap { Self.presentable(system.runningName(bundleID: $0)) }
            ?? Self.presentable(info?.name)
            ?? Self.cleanedName((appPath as NSString).lastPathComponent)
            ?? "App"
        let role: IslandAppIdentity.MediaRole
        if let cached = roleByPath[appPath] {
            role = cached
        } else {
            var found = Self.role(category: info?.category)
            if found == .other, system.isBrowser(appPath: appPath) { found = .browser }
            if found == .other { found = Self.knownRole(bundleID) }
            if roleByPath.count >= capacity { roleByPath.removeAll() }
            roleByPath[appPath] = found
            role = found
        }
        return IslandAppIdentity(key: bundleID ?? appPath, bundleID: bundleID, bundlePath: appPath, name: name, role: role)
    }

    private func store(_ identity: IslandAppIdentity, pid: Int32, start: UInt64?) {
        byPID[pid] = (identity, start)
        order.append(pid)
        while order.count > capacity { byPID.removeValue(forKey: order.removeFirst()) }
    }

    private func touch(_ pid: Int32) {
        order.removeAll { $0 == pid }
        order.append(pid)
    }

    // MARK: Pure helpers

    /// macOS daemons that stand for an app (polish only).
    nonisolated static let systemAliases: [String: String] = ["avconferenced": "com.apple.FaceTime"]

    /// An executable of macOS itself (outside any app): /System, /usr (not /usr/local), /bin,
    /// /sbin, /Library/Apple.
    nonisolated static func isSystemPath(_ path: String) -> Bool {
        if path.hasPrefix("/usr/local/") { return false }
        return ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
    }

    nonisolated static func webIdentity(_ bundleID: String) -> IslandAppIdentity {
        IslandAppIdentity(key: IslandMediaSource.webAudioID, bundleID: nil, bundlePath: nil, name: "Web page", role: .browser)
    }

    /// The outermost `.app` on a path ("/Applications/X.app/Contents/Frameworks/X Helper.app/…" →
    /// "/Applications/X.app"), nil when the path is inside no app.
    nonisolated static func outermostApp(_ path: String) -> String? {
        let parts = (path as NSString).pathComponents
        guard let index = parts.firstIndex(where: { $0.lowercased().hasSuffix(".app") }) else { return nil }
        return NSString.path(withComponents: Array(parts[...index]))
    }

    /// Media categories (LSApplicationCategoryType) whose sound is the point.
    nonisolated static let playerCategories: Set<String> = [
        "public.app-category.music", "public.app-category.video", "public.app-category.entertainment",
        "public.app-category.podcasts",
    ]

    nonisolated static func role(category: String?) -> IslandAppIdentity.MediaRole {
        guard let category = category?.lowercased() else { return .other }
        return playerCategories.contains(category) ? .player : .other
    }

    /// Polish only: well-known apps that may not declare a category. Unknown apps never need it.
    nonisolated static func knownRole(_ bundleID: String?) -> IslandAppIdentity.MediaRole {
        guard let bundleID else { return .other }
        if IslandMediaSource.players.contains(bundleID) { return .player }
        if IslandMediaSource.browsers.contains(bundleID) { return .browser }
        return .other
    }

    /// Whether `text` looks like a bundle ID ("com.example.App"): never shown.
    nonisolated static func looksLikeBundleID(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, !text.contains(" ") else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }
    }

    /// `text` trimmed when it is a presentable name, else nil.
    nonisolated static func presentable(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty,
              !looksLikeBundleID(trimmed) else { return nil }
        return trimmed
    }

    /// A file or process name made presentable: no extension, no helper suffix, hyphens and
    /// underscores as spaces, title case only when it was all lowercase. A bundle-ID-like name
    /// keeps its last part. Text in any script is kept as it is (no bidi marks are added).
    nonisolated static func cleanedName(_ raw: String) -> String? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if looksLikeBundleID(name) {
            name = String(name.split(separator: ".").last ?? "")
            if name.lowercased() == "helper" { return nil }
        } else {
            let ext = (name as NSString).pathExtension
            if !ext.isEmpty, ext.count <= 9, ext.allSatisfy({ $0.isLetter }), !name.hasPrefix(".") {
                name = (name as NSString).deletingPathExtension
            }
        }
        if let range = name.range(of: #"[\s\-_.]helper(\s*\([^)]*\))?$"#, options: [.regularExpression, .caseInsensitive]) {
            name.removeSubrange(range)
        }
        name = name.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        name = name.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        guard !name.isEmpty else { return nil }
        if name == name.lowercased(), name != name.uppercased() { name = name.capitalized }
        return name
    }
}

/// The app identity behind each activity a source posted, for the views (the app's icon).
/// Read `identity(forActivityID:)`; an entry lives as long as the activity (an ongoing one until
/// it ends, a transient until its time runs out: no timer, it simply stops answering).
@MainActor enum IslandAppPresence {
    private static var byActivity: [String: (identity: IslandAppIdentity, until: Date?)] = [:]

    static func identity(forActivityID id: String, now: Date = Date()) -> IslandAppIdentity? {
        guard let entry = byActivity[id] else { return nil }
        if let until = entry.until, now >= until {
            byActivity.removeValue(forKey: id)
            return nil
        }
        return entry.identity
    }

    static func set(_ identity: IslandAppIdentity?, for id: String, until: Date? = nil) {
        if let identity {
            byActivity[id] = (identity, until)
            // The face will draw this app's icon: resolve it off the main thread now, once.
            if identity.bundlePath == nil, !identity.isSystem, let bundleID = identity.bundleID {
                IslandAppIcon.prefetch(bundleID)
            }
        } else {
            byActivity.removeValue(forKey: id)
        }
    }

    /// The one call for a face: the app icon of the activity's app, from its bundle path (any
    /// app, bundled or not), else its bundle ID; nil for none (draw
    /// `IslandAppIdentity.fallbackSymbol`) and for macOS daemons.
    static func icon(forActivityID id: String, now: Date = Date()) -> NSImage? {
        guard let identity = identity(forActivityID: id, now: now), !identity.isSystem else { return nil }
        if let path = identity.bundlePath { return pathIcon(path) }
        return identity.bundleID.flatMap { IslandAppIcon.image(for: $0) }
    }

    private static var icons: [String: NSImage] = [:]
    private static var iconOrder: [String] = []

    private static func pathIcon(_ path: String) -> NSImage {
        if let hit = icons[path] { return hit }
        let image = NSWorkspace.shared.icon(forFile: path)
        icons[path] = image
        iconOrder.append(path)
        if iconOrder.count > 8 { icons.removeValue(forKey: iconOrder.removeFirst()) }
        return image
    }
}

/// One audio process: from Core Audio (with its PID), or parsed from `audio.clients`
/// ("<bundle id> (in, out) · …"; a "[<pid>]" before the roles is read too).
struct IslandAudioProcess: Equatable, Sendable {
    var pid: Int32?
    var bundleID: String?
    var input: Bool
    var output: Bool

    static func parse(clients: MetricValue?) -> [IslandAudioProcess] {
        SensorValues.text(clients).map(parse) ?? []
    }

    static func parse(_ text: String) -> [IslandAudioProcess] {
        guard text.lowercased() != "none" else { return [] }
        return text.components(separatedBy: "·").compactMap { entry in
            let trimmed = entry.trimmingCharacters(in: .whitespaces)
            guard let open = trimmed.lastIndex(of: "(") else { return nil }
            let roles = trimmed[open...].lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "()"))
                .components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            var head = trimmed[..<open].trimmingCharacters(in: .whitespaces)
            var pid: Int32?
            if head.hasSuffix("]"), let bracket = head.lastIndex(of: "[") {
                pid = Int32(head[head.index(after: bracket)..<head.index(before: head.endIndex)])
                head = head[..<bracket].trimmingCharacters(in: .whitespaces)
            }
            let id: String? = head.isEmpty || head == "-" ? nil : head
            guard id != nil || pid != nil else { return nil }
            return IslandAudioProcess(pid: pid, bundleID: id, input: roles.contains("in"), output: roles.contains("out"))
        }
    }
}

/// The fallback system when no live one is wired (tests, previews): bundle IDs only, names
/// from the environment's `appName`.
@MainActor final class IslandNamedAppSystem: IslandAppSystem {
    private let appName: @MainActor (String) -> String
    init(appName: @escaping @MainActor (String) -> String) { self.appName = appName }
    func process(pid: Int32) -> IslandRunningProcess? { nil }
    func parentPID(of pid: Int32) -> Int32? { nil }
    func appPath(bundleID: String) -> String? { nil }
    func bundleInfo(atPath path: String) -> IslandBundleInfo? { nil }
    func runningName(bundleID: String) -> String? { appName(bundleID) }
    func isBrowser(appPath: String) -> Bool { false }
    func startTime(pid: Int32) -> UInt64? { nil }
    func audioProcesses() -> [IslandAudioProcess]? { nil }
    func observeTermination(_ handler: @escaping @MainActor (Int32) -> Void) -> ObservationToken? { nil }
}
