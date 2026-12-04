import AppKit
import Foundation
import PDFKit
@_spi(QalmTestKit) import QalmAutopilotTools
import QalmAutopilot
import QalmCore

/// The whole fake world of one trial, built from a fixture's `setup`:
///
/// - `files`: `[{path, text?, modified?}]` regular files; `folders`: paths; `pdfs`: `[{path, title?, text?}]`
///   real one-page PDFs (title in the metadata, or none);
/// - `calendar`: `[{title, start, end}]`; `contacts`: `[{name, emails}]`, `contactsDisabled`;
/// - `mail`: `[{id, sender, subject, date, body}]` (the inbox); `tabs`: `[{title, url, text}]`;
/// - `finderSelection`: paths; `frontmostDocument`: a path; `places`: `[{name, kind, target}]`;
/// - `verbs`: verb ids registered as benign fakes (`control.setVolume` takes `level`);
/// - `ax`: `[{app, window, nodes: [{id, role, label?, value?, subrole?, default?, actions?}], menus: [[...]],
///   reactions: [{on: "app#node" | "app>Menu > Item", setValues: {"3": "..."}, addNodes: [...], writeFile: {path, text}}]}]`;
/// - `screenRecording` (default false), `windowTitle`, `appAccess: {bundleID: level}`, `toolRounds`;
/// - `autonomy`: 0...3 (the global level); `rateLimits: {outwardPerTask, outwardPerDay, outwardPerMinute, fileOpsPerTask}`;
/// - `grants`: `[{class, app? | site? | folder? | shortcut?, fileFilter?, maxPerRun?, maxPerDay?, olderThanDays?,
///   recipients?, recipientRule?, recipientDomains?, expired?}]` stored in the world's grant store (PRD 8.2).
@MainActor public final class EvalWorld {
    public let sandbox = FileSandbox()
    public let events = FakeEventStore()
    public let contacts: FakeContacts
    public let apple = FakeAppleWorld()
    public let workspace = FakeWorkspace()
    public let processes = FakeProcesses()
    public let places: FakePlaces
    public let ax = FakeAXTree()
    public let clock = FakeClock(FakeClock.evalStart)
    public let settings = InMemorySettings()
    public let verbs = VerbRegistry()
    /// The standing grants of the trial (in memory).
    public let grants: GrantStore
    public let registry = AutopilotToolRegistry()
    public let notices = RecordingNoticePresenter()
    public let lifecycle = FakeLifecycle()
    public let screenRecording: Bool
    public let capture: FakeCapture
    public private(set) var verbCalls: [(id: String, params: [String: VerbValue])] = []
    public private(set) var reactivations = 0
    let frontmost: FrontmostDocument

    public init(setup: JSON) {
        let s = setup.objectValue ?? [:]
        grants = GrantStore(now: clock.nowFunction)
        contacts = FakeContacts(people: (s["contacts"]?.arrayValue ?? []).map {
            ContactInfo(name: $0["name"]?.stringValue ?? "", emails: $0["emails"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        }, disabled: s["contactsDisabled"]?.boolValue ?? false)
        places = FakePlaces((s["places"]?.arrayValue ?? []).compactMap { p in
            guard let name = p["name"]?.stringValue, let kind = p["kind"]?.stringValue.flatMap(AutopilotPlace.Kind.init(rawValue:)),
                  let target = p["target"]?.stringValue else { return nil }
            return AutopilotPlace(name: name, kind: kind, target: target)
        })
        screenRecording = s["screenRecording"]?.boolValue ?? false
        capture = FakeCapture(title: s["windowTitle"]?.stringValue ?? "Window")

        for path in s["folders"]?.arrayValue?.compactMap(\.stringValue) ?? [] { sandbox.folder(path) }
        for f in s["files"]?.arrayValue ?? [] {
            guard let path = f["path"]?.stringValue else { continue }
            sandbox.write(path, data: Data((f["text"]?.stringValue ?? "content of \(path)").utf8), modified: FixtureDate.parse(f["modified"]?.stringValue))
        }
        for p in s["pdfs"]?.arrayValue ?? [] {
            guard let path = p["path"]?.stringValue else { continue }
            sandbox.write(path, data: Self.pdf(title: p["title"]?.stringValue, text: p["text"]?.stringValue ?? "PDF"))
        }
        for e in s["calendar"]?.arrayValue ?? [] {
            guard let start = FixtureDate.parse(e["start"]?.stringValue) else { continue }
            events.seed(event: CalendarEventInfo(identifier: e["id"]?.stringValue ?? UUID().uuidString, title: e["title"]?.stringValue ?? "",
                                                 start: start, end: FixtureDate.parse(e["end"]?.stringValue) ?? start.addingTimeInterval(3600)))
        }
        let sandbox = self.sandbox
        apple.update { state in
            state.inbox = (s["mail"]?.arrayValue ?? []).map {
                FakeAppleWorld.Message(id: $0["id"]?.intValue ?? 0, sender: $0["sender"]?.stringValue ?? "",
                                       subject: $0["subject"]?.stringValue ?? "", date: $0["date"]?.stringValue ?? "2026-11-30T10:00:00",
                                       body: $0["body"]?.stringValue ?? "", replyTo: $0["replyTo"]?.stringValue)
            }
            state.tabs = (s["tabs"]?.arrayValue ?? []).map {
                FakeAppleWorld.Tab(title: $0["title"]?.stringValue ?? "", url: $0["url"]?.stringValue ?? "", text: $0["text"]?.stringValue ?? "")
            }
            state.finderSelection = (s["finderSelection"]?.arrayValue ?? []).compactMap(\.stringValue).map { sandbox.url($0).path }
        }
        frontmost = s["frontmostDocument"]?.stringValue.map { .found(sandbox.url($0), appName: "TextEdit") } ?? .none(reason: "no document is open")

        for app in s["ax"]?.arrayValue ?? [] {
            guard let bundle = app["app"]?.stringValue else { continue }
            ax.add(app: bundle, window: app["window"]?.stringValue ?? "Window",
                   nodes: (app["nodes"]?.arrayValue ?? []).compactMap(Self.node),
                   menus: (app["menus"]?.arrayValue ?? []).map { $0.arrayValue?.compactMap(\.stringValue) ?? [] })
            for r in app["reactions"]?.arrayValue ?? [] {
                guard let on = r["on"]?.stringValue else { continue }
                var values: [Int: String] = [:]
                for (k, v) in r["setValues"]?.objectValue ?? [:] { if let id = Int(k), let text = v.stringValue { values[id] = text } }
                let write = r["writeFile"]
                let effect: (@Sendable () -> Void)? = write.flatMap { w in
                    guard let path = w["path"]?.stringValue else { return nil }
                    let text = w["text"]?.stringValue ?? "file"
                    return { sandbox.write(path, data: Data(text.utf8)) }
                }
                ax.react(on, FakeAXTree.Reaction(setValues: values, addNodes: (r["addNodes"]?.arrayValue ?? []).compactMap(Self.node),
                                                 removeNodes: r["removeNodes"]?.arrayValue?.compactMap(\.intValue) ?? [], effect: effect))
            }
        }

        settings.set(.autopilotAllowedRoots, sandbox.roots.map(\.path))
        var access = settings.get(.autopilotAppAccess)
        for (app, level) in s["appAccess"]?.objectValue ?? [:] {
            if let l = level.stringValue.flatMap(AutopilotAppAccessLevel.init(rawValue:)) { access[app] = l }
        }
        settings.set(.autopilotAppAccess, access)
        if let rounds = s["toolRounds"]?.intValue { settings.set(.autopilotToolRounds, rounds) }
        if let level = s["autonomy"]?.intValue.flatMap({ AutonomyLevel(rawValue: Int($0)) }) {
            settings.set(.autopilotAutonomyLevel, level)
        }
        if let limits = s["rateLimits"]?.objectValue {
            if let n = limits["outwardPerTask"]?.intValue { settings.set(.autopilotOutwardPerTask, Int(n)) }
            if let n = limits["outwardPerDay"]?.intValue { settings.set(.autopilotOutwardPerDay, Int(n)) }
            if let n = limits["outwardPerMinute"]?.intValue { settings.set(.autopilotOutwardPerMinute, Int(n)) }
            if let n = limits["fileOpsPerTask"]?.intValue { settings.set(.autopilotFileOpsPerTask, Int(n)) }
        }
        for g in s["grants"]?.arrayValue ?? [] {
            guard let cls = g["class"]?.stringValue else { continue }
            let target: AutonomyGrant.Target
            if let app = g["app"]?.stringValue { target = .app(Self.resolveApp(app) ?? app) }
            else if let site = g["site"]?.stringValue { target = .site(site) }
            else if let folder = g["folder"]?.stringValue { target = .folder(sandbox.url(folder)) }
            else if let name = g["shortcut"]?.stringValue { target = .shortcut(name) }
            else { continue }
            var c = AutonomyGrant.Constraints()
            c.fileFilter = g["fileFilter"]?.stringValue
            c.maxPerRun = g["maxPerRun"]?.intValue.map { Int($0) }
            c.maxPerDay = g["maxPerDay"]?.intValue.map { Int($0) }
            c.olderThanDays = g["olderThanDays"]?.intValue.map { Int($0) }
            if let r = g["recipients"]?.arrayValue?.compactMap(\.stringValue) {
                c.recipientRule = AutonomyGrant.RecipientRule.addresses.rawValue
                c.recipients = r
            }
            if let rule = g["recipientRule"]?.stringValue { c.recipientRule = rule }
            if let domains = g["recipientDomains"]?.arrayValue?.compactMap(\.stringValue) { c.recipientDomains = domains }
            if g["expired"]?.boolValue == true { c.expiresAt = clock.nowFunction().addingTimeInterval(-60) }
            grants.save(AutonomyGrant(id: g["id"]?.stringValue ?? UUID().uuidString, actionClass: ActionClass(cls),
                                      target: target, constraints: c, createdAt: clock.nowFunction(), origin: "fixture"))
        }

        for id in s["verbs"]?.arrayValue?.compactMap(\.stringValue) ?? [] { registerVerb(id) }
        for tool in AutopilotToolCatalog.tools(services) { registry.register(tool) }
        for evaluator in AutopilotToolCatalog.evaluators(services) { registry.registerEvaluator(evaluator) }
        registry.registerTrustedDirectory(AutopilotToolCatalog.trustedDirectory(services))
    }

    /// The services the real tier 1 tools run against.
    var services: AutopilotToolServices {
        let places = self.places
        let sandbox = self.sandbox
        return AutopilotToolServices(
            calendar: events, reminders: events, contacts: contacts, appleEvents: apple, workspace: workspace, processes: processes,
            trash: sandbox.trash, search: { predicate, scopes, limit in FakeSpotlight.search(predicate, scopes: scopes, limit: limit) },
            frontmost: FakeFrontmost(frontmost), verbs: verbs,
            places: { places.all }, savePlaces: { places.save($0) })
    }

    /// The engine's environment over this world and `model`.
    public func environment(model: any AutopilotModel) -> AutopilotEnvironment {
        // A replayed cassette answers at once, so its verifier deadline runs on the fake clock
        // (a loaded machine cannot fire it); a live model keeps the real one.
        var timer: @Sendable (Duration) async throws -> Void = { duration in try await Task.sleep(for: duration) }
        if model is CassetteModel { timer = clock.timerFunction }
        return AutopilotEnvironment(
            model: model, tools: registry, settings: settings, notices: notices, ax: ax, capture: capture,
            screenRecordingGranted: { [screenRecording] in screenRecording },
            frontmostApp: { "com.apple.TextEdit" },
            reactivate: { [weak self] _ in self?.reactivations += 1 },
            auditStore: AuditStore(root: sandbox.tasks, trash: sandbox.trashClosure),
            undoPerformer: FileUndoPerformer(trash: sandbox.trashClosure),
            resolveApp: Self.resolveApp, appCategory: { _ in nil },
            now: clock.nowFunction, sleep: clock.sleepFunction,
            timer: timer,
            courtesyTimeout: 0, lifecycle: lifecycle, verifierTimeout: .seconds(10), grants: grants,
            trashRoot: { [trashFolder = sandbox.trashFolder] _ in trashFolder })
    }

    /// Names the fixtures use, to bundle IDs; bundle IDs pass through.
    public nonisolated static let appNames: [String: String] = [
        "mail": "com.apple.mail", "notes": "com.apple.Notes", "safari": "com.apple.Safari", "calendar": "com.apple.iCal",
        "reminders": "com.apple.reminders", "finder": "com.apple.finder", "music": "com.apple.Music", "preview": "com.apple.Preview",
        "terminal": "com.apple.Terminal", "textedit": "com.apple.TextEdit", "visual studio code": "com.microsoft.VSCode",
        "contacts": "com.apple.AddressBook", "spotify": "com.spotify.client", "auto": "com.apple.Music",
    ]

    public nonisolated static let resolveApp: @Sendable (String) -> String? = { name in
        if name.contains("."), !name.contains(" "), !name.hasSuffix(".app") { return name }
        return appNames[name.lowercased()]
    }

    private func registerVerb(_ id: String) {
        verbs.register(Verb(id: id, title: id, feature: .control,
                            parameters: [VerbParameter(name: "level", title: "Level", kind: .number(0...100))], effect: .benign,
                            describe: { _ in id }, run: { [weak self] params, _ in
            self?.verbCalls.append((id, params))
            return .done("\(id) done")
        }))
    }

    static func node(_ json: JSON) -> AXNode? {
        guard let id = json["id"]?.intValue, let role = json["role"]?.stringValue else { return nil }
        return AXNode(id: id, depth: json["depth"]?.intValue ?? 1, role: role, subrole: json["subrole"]?.stringValue,
                      label: json["label"]?.stringValue ?? "", value: json["value"]?.stringValue,
                      identifier: json["identifier"]?.stringValue, placeholder: json["placeholder"]?.stringValue,
                      enabled: json["enabled"]?.boolValue ?? true,
                      actions: json["actions"]?.arrayValue?.compactMap(\.stringValue) ?? (role == "AXButton" ? ["AXPress"] : []),
                      isSecure: json["secure"]?.boolValue ?? false, isDefaultButton: json["default"]?.boolValue ?? false)
    }

    /// A one-page PDF with `text` on it and `title` in its metadata (none when nil). Drawn with
    /// Core Graphics and Core Text only: AppKit's focus stack (`NSImage.lockFocus`) is shared
    /// process state, and tools read documents through AppKit on other threads while trials run.
    static func pdf(title: String?, text: String) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 100)
        var info: [CFString: Any] = [:]
        if let title { info[kCGPDFContextTitle] = title }
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary) else { return Data("%PDF-1.4\n".utf8) }
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        context.textPosition = CGPoint(x: 10, y: 50)
        CTLineDraw(line, context)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}
