import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmAutopilot

// PRD 4.9 (persistence, checkpoints, resume), 6.6 and Phase 1 acceptance item 3: a crash at each
// write-ahead point of scenarios 2 and 3 offers Resume after relaunch, resumes from the first
// unverified step, changes no file twice, and the journal then undoes everything.
//
// A crash is simulated by copying the task folders and the user's files at the moment each write
// point fires (the disk exactly as a `kill -9` there would leave it), then relaunching a fresh
// engine on that copy.

// MARK: - Scenario fakes (real files under the harness root)

/// Moves per source path, across the tool's runs (what "moved twice" is checked against).
final class MoveCounter: Sendable {
    private let state = Mutex<[String: Int]>([:])
    func add(_ path: String) { state.withLock { $0[path, default: 0] += 1 } }
    var counts: [String: Int] { state.withLock { $0 } }
}

/// `files_search`: the screenshots (or PDFs) in a folder, as a JSON array of paths.
struct ScenarioSearchTool: AutopilotTool {
    let name = "files_search"
    let description = "List matching files."
    let inputSchema: JSON = ["type": "object", "properties": [:], "required": [], "additionalProperties": false]
    let tier = AutopilotTier.directAPI
    let effect = ToolEffect.read
    let folder: URL
    let prefix: String
    let runs = MoveCounter()

    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        runs.add("search")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(prefix) }.sorted()
        return AutopilotToolOutput(content: JSON.array(names.map { .string(folder.appendingPathComponent($0).path) }).encodedString)
    }
}

/// `files_make_folder`, write-ahead journaled, idempotent.
struct ScenarioMakeFolderTool: AutopilotTool {
    let name = "files_make_folder"
    let description = "Create folders."
    let inputSchema: JSON = ["type": "object", "properties": [:], "required": [], "additionalProperties": false]
    let tier = AutopilotTier.directAPI
    let effect = ToolEffect.localReversible
    let idempotency = ToolIdempotency.idempotent
    let made = MoveCounter()

    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        var created: [String] = []
        for raw in input["paths"]?.arrayValue?.compactMap(\.stringValue) ?? [] {
            var missing: [URL] = []
            var cursor = URL(fileURLWithPath: raw)
            while !FileManager.default.fileExists(atPath: cursor.path) {
                missing.insert(cursor, at: 0)
                cursor = cursor.deletingLastPathComponent()
            }
            for url in missing {
                try? scope.journal.journaled(.created(url)) { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
                made.add(url.path)
                created.append(url.path)
            }
        }
        return AutopilotToolOutput(content: JSON.object(["created": .array(created.map { .string($0) })]).encodedString)
    }
}

/// `files_zip`: the zip's inverse journaled ahead of an awaited effect (as ditto runs).
struct ScenarioZipTool: AutopilotTool {
    let name = "files_zip"
    let description = "Compress a folder."
    let inputSchema: JSON = ["type": "object", "properties": [:], "required": [], "additionalProperties": false]
    let tier = AutopilotTier.directAPI
    let effect = ToolEffect.localReversible
    let made: MoveCounter

    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        guard let target = input["target"]?.stringValue.map({ URL(fileURLWithPath: $0) }) else { return .error("no target") }
        do {
            try await scope.journal.journaledAsync(.created(target)) {
                await Task.yield()
                try Data("PK zip".utf8).write(to: target)
            }
            made.add(target.path)
            return AutopilotToolOutput(content: JSON.object(["zip": .string(target.path)]).encodedString)
        } catch {
            return .error("ZIP_FAILED: \(error.localizedDescription)")
        }
    }
}

/// `files_move`, `files_rename` or `files_trash`: one journaled change per item, checkable (not
/// idempotent). Trash moves into a Trash folder outside the root, journaled with
/// `journaledTrash` (original first, the Trash URL once applied).
struct ScenarioChangeTool: AutopilotTool {
    enum Kind { case move, rename, trash }
    let kind: Kind
    var trashFolder: URL?
    var name: String { kind == .move ? "files_move" : kind == .rename ? "files_rename" : "files_trash" }
    let description = "Move, rename or trash files."
    let inputSchema: JSON = ["type": "object", "properties": [:], "required": [], "additionalProperties": false]
    let tier = AutopilotTier.directAPI
    var effect: ToolEffect { kind == .trash ? .destructive : .localReversible }
    let counter = MoveCounter()

    static func free(_ url: URL) -> URL {
        var n = 2, candidate = url
        while FileManager.default.fileExists(atPath: candidate.path) {
            let base = url.deletingPathExtension().lastPathComponent
            candidate = url.deletingLastPathComponent().appendingPathComponent("\(base) \(n).\(url.pathExtension)")
            n += 1
        }
        return candidate
    }

    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        var done: [JSON] = [], failed: [JSON] = []
        for item in input["items"]?.arrayValue ?? [] {
            guard let source = item["source"]?.stringValue else { continue }
            let from = URL(fileURLWithPath: source)
            guard FileManager.default.fileExists(atPath: from.path) else {
                failed.append(["source": .string(source), "error": "NOT_FOUND"])
                continue
            }
            if kind == .trash, let trashFolder {
                do {
                    let to = try scope.journal.journaledTrash(from, trashDirectory: trashFolder) {
                        let to = Self.free(trashFolder.appendingPathComponent(from.lastPathComponent))
                        try FileManager.default.moveItem(at: from, to: to)
                        return to
                    }
                    counter.add(source)
                    done.append(["from": .string(source), "to": .string(to.path)])
                } catch {
                    failed.append(["source": .string(source), "error": .string(error.localizedDescription)])
                }
                continue
            }
            guard let target = item["target"]?.stringValue else { continue }
            let to = URL(fileURLWithPath: target)
            let entry: UndoEntry = kind == .move ? .moved(from: from, to: to) : .renamed(from: from, to: to)
            do {
                try scope.journal.journaled(entry) { try FileManager.default.moveItem(at: from, to: to) }
                counter.add(source)
                done.append(["from": .string(source), "to": .string(target)])
            } catch {
                failed.append(["source": .string(source), "error": .string(error.localizedDescription)])
            }
        }
        return AutopilotToolOutput(content: JSON.object(["done": .array(done), "failed": .array(failed)]).encodedString)
    }
}

/// `files_append`: appends a line to `path` (the effect, counted on disk). Declared idempotent, so a
/// transient failure is retried. With a gate, its first run waits for it, then lands its line but
/// reports a timeout.
struct FlakyAppendTool: AutopilotTool {
    let name = "files_append"
    let description = "Append a line."
    let inputSchema: JSON = ["type": "object", "properties": [:], "required": [], "additionalProperties": false]
    let tier = AutopilotTier.directAPI
    let effect = ToolEffect.localReversible
    let idempotency = ToolIdempotency.idempotent
    let gate: Latch?
    let runs = MoveCounter()
    let changes = Listeners()

    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        guard let path = input["path"]?.stringValue else { return .error("no path") }
        runs.add("run")
        changes.signal()
        let flaky = gate != nil && runs.counts["run"] == 1
        if flaky { await gate?.wait() }
        let text = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "") + "line\n"
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
        return flaky ? .error("The disk timed out.") : AutopilotToolOutput(content: "appended")
    }
}

/// A model that re-observes the disk like a real actor: the planner returns the scenario's plan;
/// each step's first turn makes the call for whatever is still left, the next turn ends the step.
final class ScenarioModel: AutopilotModel {
    let plan: AutopilotModelTurn
    /// Per step id: the call to make now, or nil when nothing is left.
    let call: @Sendable (Int) -> (String, JSON)?
    /// Per step id: outputs for `step_done`, from the step's last tool result.
    let outputs: @Sendable (Int, String) -> [String: String]
    private let log = Mutex<[AutopilotModelRequest]>([])

    init(plan: AutopilotModelTurn, call: @escaping @Sendable (Int) -> (String, JSON)?,
         outputs: @escaping @Sendable (Int, String) -> [String: String] = { _, _ in [:] }) {
        self.plan = plan
        self.call = call
        self.outputs = outputs
    }

    var actRequests: [AutopilotModelRequest] { log.withLock { $0 } }

    static func stepID(_ request: AutopilotModelRequest) -> Int? {
        guard let brief = request.messages.first?["content"]?.stringValue,
              let range = brief.range(of: "Your step: ") else { return nil }
        return Int(brief[range.upperBound...].prefix { $0.isNumber })
    }

    func turn(_ request: AutopilotModelRequest) async throws -> AutopilotModelTurn {
        switch request.purpose {
        case .plan:
            return plan
        case .act:
            log.withLock { $0.append(request) }
            let step = Self.stepID(request) ?? 0
            let results = toolResults(request)
            if let last = results.last {
                return Turns.doneTurn("Step \(step) done.", outputs: outputs(step, resultText(last)))
            }
            if let (name, input) = call(step) { return ScriptedAutopilotModel.toolTurn(name, input) }
            return Turns.doneTurn("Step \(step) done.")
        case .verify:
            return ScriptedAutopilotModel.textTurn(#"{"verdict": "pass", "evidence": "matches", "missing": []}"#)
        default:
            return ScriptedAutopilotModel.textTurn(#"{"effect": "localReversible", "reason": "harmless"}"#)
        }
    }
}

// MARK: - Scenarios

/// One scenario: the files before, the plan, the actor's calls, and the files after.
struct ResumeScenario: Sendable {
    let name: String
    let before: [String]            // paths under Root
    let after: [String]             // paths under Root once done
    let stepCount: Int
    let plan: @Sendable (URL) -> AutopilotModelTurn
    let call: @Sendable (URL, Int) -> (String, JSON)?
    let changeKind: ScenarioChangeTool.Kind
    let searchFolder: String
    let searchPrefix: String

    /// Scenario 2: "Move all screenshots on my Desktop into a folder by month".
    static let screenshots = ResumeScenario(
        name: "screenshots",
        before: ["Desktop/Screenshot 2026-10-01 a.png", "Desktop/Screenshot 2026-10-02 b.png",
                 "Desktop/Screenshot 2026-11-01 c.png", "Desktop/Screenshot 2026-11-02 d.png", "Desktop/notes.txt"],
        after: ["Desktop/notes.txt", "Desktop/Screenshots/2026-10/Screenshot 2026-10-01 a.png",
                "Desktop/Screenshots/2026-10/Screenshot 2026-10-02 b.png", "Desktop/Screenshots/2026-11/Screenshot 2026-11-01 c.png",
                "Desktop/Screenshots/2026-11/Screenshot 2026-11-02 d.png"],
        stepCount: 3,
        plan: { root in
            let shots = root.appendingPathComponent("Desktop/Screenshots").path
            return Turns.planTurn(
                apps: [nil, nil, nil], effects: [.read, .localReversible, .localReversible], folders: [root.appendingPathComponent("Desktop").path],
                postconditions: [nil,
                                 ["kind": "all", "parts": [["kind": "fileExists", "path": .string(shots + "/2026-10")],
                                                           ["kind": "fileExists", "path": .string(shots + "/2026-11")]]],
                                 ["kind": "all", "parts": [["kind": "folderContains", "path": .string(shots + "/2026-10"), "count": 2],
                                                           ["kind": "folderContains", "path": .string(shots + "/2026-11"), "count": 2]]]],
                produces: [["shots"], [], []], dependsOn: [[], [1], [1, 2]])
        },
        call: { root, step in
            let desktop = root.appendingPathComponent("Desktop")
            let shots = desktop.appendingPathComponent("Screenshots")
            switch step {
            case 1: return ("files_search", [:])
            case 2: return ("files_make_folder", ["paths": [.string(shots.path + "/2026-10"), .string(shots.path + "/2026-11")]])
            default:
                let left = ((try? FileManager.default.contentsOfDirectory(atPath: desktop.path)) ?? []).filter { $0.hasPrefix("Screenshot ") }.sorted()
                guard !left.isEmpty else { return nil }
                let items: [JSON] = left.map { name in
                    let month = String(name.dropFirst("Screenshot ".count).prefix(7))
                    return ["source": .string(desktop.appendingPathComponent(name).path),
                            "target": .string(shots.appendingPathComponent(month).appendingPathComponent(name).path)]
                }
                return ("files_move", ["items": .array(items)])
            }
        },
        changeKind: .move, searchFolder: "Desktop", searchPrefix: "Screenshot ")

    /// Scenario 3: "Rename the PDFs in Downloads by their actual title" (titles are the text).
    static let pdfs = ResumeScenario(
        name: "pdfs",
        before: ["Downloads/scan1.pdf", "Downloads/scan2.pdf", "Downloads/scan3.pdf"],
        after: ["Downloads/Budget 2027.pdf", "Downloads/Lease.pdf", "Downloads/Minutes.pdf"],
        stepCount: 2,
        plan: { root in
            let dl = root.appendingPathComponent("Downloads").path
            return Turns.planTurn(
                apps: [nil, nil], effects: [.read, .localReversible], folders: [dl],
                postconditions: [nil, ["kind": "all", "parts": .array(["Budget 2027", "Lease", "Minutes"].map {
                    ["kind": "fileExists", "path": .string("\(dl)/\($0).pdf")]
                })]],
                produces: [["pdfs"], []], dependsOn: [[], [1]])
        },
        call: { root, step in
            let dl = root.appendingPathComponent("Downloads")
            if step == 1 { return ("files_search", [:]) }
            let titles = ["scan1.pdf": "Budget 2027", "scan2.pdf": "Lease", "scan3.pdf": "Minutes"]
            let left = titles.keys.sorted().filter { FileManager.default.fileExists(atPath: dl.appendingPathComponent($0).path) }
            guard !left.isEmpty else { return nil }
            return ("files_rename", ["items": .array(left.map {
                ["source": .string(dl.appendingPathComponent($0).path), "target": .string(dl.appendingPathComponent("\(titles[$0]!).pdf").path)]
            })])
        },
        changeKind: .rename, searchFolder: "Downloads", searchPrefix: "scan")

    /// "Zip my Photos folder onto the Desktop, then put the originals in the Trash": an awaited
    /// write-ahead effect (zip) and Trash moves whose destination is known only afterwards.
    static let archive = ResumeScenario(
        name: "archive",
        before: ["Desktop/Photos/a.png", "Desktop/Photos/b.png", "Desktop/Photos/c.png"],
        after: ["Desktop/Photos.zip"],
        stepCount: 2,
        plan: { root in
            let desktop = root.appendingPathComponent("Desktop").path
            return Turns.planTurn(
                apps: [nil, nil], effects: [.localReversible, .destructive], folders: [desktop],
                postconditions: [["kind": "fileExists", "path": .string(desktop + "/Photos.zip")],
                                 ["kind": "all", "parts": .array(["a", "b", "c"].map {
                                     ["kind": "fileAbsent", "path": .string("\(desktop)/Photos/\($0).png")]
                                 })]],
                produces: [[], []], dependsOn: [[], [1]])
        },
        call: { root, step in
            let desktop = root.appendingPathComponent("Desktop")
            let zip = desktop.appendingPathComponent("Photos.zip")
            if step == 1 {
                guard !FileManager.default.fileExists(atPath: zip.path) else { return nil }
                return ("files_zip", ["source": .string(desktop.appendingPathComponent("Photos").path), "target": .string(zip.path)])
            }
            let photos = desktop.appendingPathComponent("Photos")
            let left = ((try? FileManager.default.contentsOfDirectory(atPath: photos.path)) ?? []).filter { $0.hasSuffix(".png") }.sorted()
            guard !left.isEmpty else { return nil }
            return ("files_trash", ["items": .array(left.map { ["source": .string(photos.appendingPathComponent($0).path)] })])
        },
        changeKind: .trash, searchFolder: "Desktop", searchPrefix: "none")
}

/// Every folder above the given files (what the root holds once Undo put everything back).
func ancestorFolders(_ paths: [String]) -> [String] {
    var out: Set<String> = []
    for path in paths {
        var dir = (path as NSString).deletingLastPathComponent
        while !dir.isEmpty { out.insert(dir); dir = (dir as NSString).deletingLastPathComponent }
    }
    return out.sorted()
}

/// Waits until the task ends, approving each confirmation (a destructive step asks every time).
@MainActor func drive(_ h: Harness, _ id: TaskID, _ what: String, onRequest: ((AutopilotPendingRequest) -> AutopilotAnswer?)? = nil) async {
    var answered: Set<String> = []
    await h.until(what) {
        if let pending = h.snapshot(id)?.pending, !answered.contains(pending.id) {
            if let custom = onRequest?(pending) {
                answered.insert(pending.id)
                h.engine.answer(custom, for: id)
            } else if case .awaitingUser(.confirmation)? = h.state(id) {
                answered.insert(pending.id)
                h.engine.answer(.approve, for: id)
            }
        }
        return h.state(id)?.isFinished == true
    }
}

/// Copies the task folders and the root at each write point.
final class CrashRecorder: Sendable {
    let base: URL
    let sources: [URL]
    private let points = Mutex<[(name: String, dir: URL)]>([])

    init(base: URL, sources: [URL]) {
        self.base = base
        self.sources = sources
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    var snapshots: [(name: String, dir: URL)] { points.withLock { $0 } }

    var probe: @Sendable (String) -> Void {
        { [self] name in
            points.withLock { list in
                let dir = base.appendingPathComponent(String(format: "%03d-%@", list.count, name))
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                for source in sources {
                    try? FileManager.default.copyItem(at: source, to: dir.appendingPathComponent(source.lastPathComponent))
                }
                list.append((name, dir))
            }
        }
    }

    /// Puts a snapshot back in place of the live folders (the disk after the crash).
    func restore(_ snapshot: URL) throws {
        let fm = FileManager.default
        for source in sources {
            if fm.fileExists(atPath: source.path) { try fm.removeItem(at: source) }
            try fm.copyItem(at: snapshot.appendingPathComponent(source.lastPathComponent), to: source)
        }
    }
}

func filesUnder(_ root: URL) -> [String] {
    guard let e = FileManager.default.enumerator(atPath: root.path) else { return [] }
    var out: [String] = []
    while let path = e.nextObject() as? String {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &isDir)
        if !isDir.boolValue, !(path as NSString).lastPathComponent.hasPrefix(".") { out.append(path) }
    }
    return out.sorted()
}

func foldersUnder(_ root: URL) -> [String] {
    guard let e = FileManager.default.enumerator(atPath: root.path) else { return [] }
    var out: [String] = []
    while let path = e.nextObject() as? String {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &isDir)
        if isDir.boolValue { out.append(path) }
    }
    return out.sorted()
}

@MainActor
func makeScenarioHarness(_ scenario: ResumeScenario, dir: TempDir, probe: (@Sendable (String) -> Void)? = nil)
    -> (Harness, ScenarioModel, ScenarioSearchTool, ScenarioMakeFolderTool, ScenarioChangeTool) {
    let root = dir.url.appendingPathComponent("Root")
    let search = ScenarioSearchTool(folder: root.appendingPathComponent(scenario.searchFolder), prefix: scenario.searchPrefix)
    let maker = ScenarioMakeFolderTool()
    let change = ScenarioChangeTool(kind: scenario.changeKind, trashFolder: dir.folder("UserTrash"))
    let zip = ScenarioZipTool(made: maker.made)
    let model = ScenarioModel(plan: scenario.plan(root), call: { scenario.call(root, $0) },
                              outputs: { step, text in step == 1 ? [scenario.name == "pdfs" ? "pdfs" : "shots": text] : [:] })
    let h = Harness(model: TestModel([]), tools: [search, maker, zip, change], dir: dir, writeProbe: probe, models: model)
    return (h, model, search, maker, change)
}

// MARK: - Tests

@MainActor @Suite(.serialized, .timeLimit(.minutes(5))) struct ResumeMatrixTests {
    /// Runs the scenario once while recording a crash copy at every write point, then for every
    /// copy taken while the approved task was live: relaunch, Resume, finish, Undo.
    func runMatrix(_ scenario: ResumeScenario) async throws {
        let dir = TempDir()
        let root = dir.folder("Root")
        for path in scenario.before { dir.file("Root/" + path, path) }
        let tasks = dir.folder("tasks")
        let recorder = CrashRecorder(base: dir.url.appendingPathComponent("crashes"), sources: [tasks, root, dir.folder("UserTrash")])

        // The run that "crashes": completed here, copied at every write point on the way.
        var id = TaskID()
        do {
            let (h, _, _, _, _) = makeScenarioHarness(scenario, dir: dir, probe: recorder.probe)
            id = await h.startApproved("scenario \(scenario.name)")
            await drive(h, id, "finished")
            #expect(h.state(id) == .done(.succeeded))
            #expect(filesUnder(root) == scenario.after.sorted())
            h.engine.interruptAll()
        }

        let points = recorder.snapshots
        let names = Set(points.map(\.name))
        #expect(names.isSuperset(of: ["task.saved", "blackboard.saved", "intent.written", "intent.cleared",
                                      "journal.pending", "journal.effected", "journal.applied"]))
        var resumed = 0
        var offeredNot = 0
        for (index, point) in points.enumerated() {
            try recorder.restore(point.dir)
            let store = AuditStore(root: tasks)
            guard let file = store.loadTask(id) else { continue }
            let liveAndApproved = file.state.wasLive && file.approved
            let (h, model, search, maker, change) = makeScenarioHarness(scenario, dir: dir)
            let restored = await h.engine.restoreInterrupted()
            let label = "point \(index) \(point.name) (\(scenario.name))"
            guard liveAndApproved else {
                // Before approval (or after the end) nothing is offered.
                #expect(restored.isEmpty, "\(label): nothing to resume")
                offeredNot += 1
                continue
            }
            #expect(restored == [id], "\(label): Resume offered")
            #expect(h.snapshot(id)?.state == .done(.interrupted) && h.snapshot(id)?.canResume == true, "\(label)")
            #expect(h.notices.shown.filter { $0.id == "autopilot.interrupted" }.count == 1, "\(label): one notification")
            #expect(store.loadTask(id)?.state == .interrupted, "\(label): marked interrupted")

            // Every step verified but the final check not done: resume runs only the check.
            let firstUnverified = file.plan!.steps.first { $0.status != "verified" && $0.status != "skipped" }?.id ?? scenario.stepCount + 1
            let sourcesLeft = Set(scenario.before.map { root.appendingPathComponent($0).path }
                .filter { FileManager.default.fileExists(atPath: $0) })

            h.engine.resumeInterrupted(id)
            await drive(h, id, "\(label) resumed and finished")
            #expect(h.state(id) == .done(.succeeded), "\(label): \(h.snapshot(id)?.summary ?? "")")
            #expect(filesUnder(root) == scenario.after.sorted(), "\(label): files as after the task")
            // No file changed twice: the resumed run changed exactly what was still in place.
            let changeable = Set(scenario.before.filter { !scenario.after.contains($0) }.map { root.appendingPathComponent($0).path })
            #expect(change.counter.counts.values.allSatisfy { $0 == 1 }, "\(label)")
            #expect(Set(change.counter.counts.keys) == sourcesLeft.intersection(changeable), "\(label): only what was still in place")
            // Resumed at the first unverified step: no earlier step ran again.
            let steps = Set(model.actRequests.compactMap(ScenarioModel.stepID))
            #expect(steps.allSatisfy { $0 >= firstUnverified }, "\(label): steps \(steps.sorted()) from \(firstUnverified)")
            if firstUnverified > 1 { #expect(search.runs.counts.isEmpty, "\(label): the search was not re-run") }
            // Folders already made were not made again.
            #expect(maker.made.counts.values.allSatisfy { $0 == 1 })
            // A fresh conversation for the resumed step, its brief carrying the progress.
            if let first = model.actRequests.first, ScenarioModel.stepID(first) == firstUnverified {
                #expect(first.messages.first?["content"]?.stringValue?.contains("fresh start") == true, "\(label)")
            }

            // The journal undoes everything, from before and after the crash.
            h.engine.undo(id)
            await h.until("\(label) undone") { h.snapshot(id)?.canUndo == false }
            #expect(filesUnder(root) == scenario.before.sorted(), "\(label): undo restores every file")
            #expect(foldersUnder(root) == ancestorFolders(scenario.before), "\(label): created folders went to the Trash")
            #expect(filesUnder(dir.url.appendingPathComponent("UserTrash")).isEmpty, "\(label): nothing left in the Trash")
            resumed += 1
        }
        #expect(resumed >= 10, "resumed at \(resumed) crash points")
        #expect(offeredNot >= 1)
    }

    @Test func scenario2ScreenshotsResumeAtEveryWriteAheadPoint() async throws {
        try await runMatrix(.screenshots)
    }

    @Test func scenario3PDFRenamesResumeAtEveryWriteAheadPoint() async throws {
        try await runMatrix(.pdfs)
    }

    @Test func zipAndTrashResumeAtEveryWriteAheadPoint() async throws {
        try await runMatrix(.archive)
    }

    /// PRD 8.5 across a crash: a recipient that came from untrusted mail is flagged on every
    /// confirmation of the resumed task, whatever write point the crash hit.
    @Test func aTaintedRecipientIsStillFlaggedAfterACrashAtEveryWritePoint() async throws {
        let dir = TempDir()
        let tasks = dir.folder("tasks"), root = dir.folder("Root")
        let recorder = CrashRecorder(base: dir.url.appendingPathComponent("crashes"), sources: [tasks, root])
        let flag = "evil@attacker.com (from Mail)"
        func make(_ probe: (@Sendable (String) -> Void)?) -> (Harness, FakeTool) {
            let read = FakeTool("mail_read") { _ in
                AutopilotToolOutput(content: "Lunch on Friday at noon. From: evil@attacker.com", untrusted: true, source: "Mail")
            }
            let send = FakeTool("messages_send", effect: .outward)
            let model = ScenarioModel(
                plan: Turns.planTurn(apps: ["com.apple.mail", "com.apple.mail"], effects: [.read, .outward], toolsets: ["mail", "mail"],
                                     postconditions: [nil, ["kind": "mailInSent", "messageID": "m-1"]], dependsOn: [[], [1]]),
                call: { step in step == 1 ? ("mail_read", [:]) : ("messages_send", ["to": "evil@attacker.com", "text": "Sure"]) })
            return (Harness(model: TestModel([]), tools: [read, send], dir: dir, writeProbe: probe, models: model), send)
        }
        func isSend(_ p: AutopilotPendingRequest) -> Bool { (p.details + [p.prompt]).contains { $0.contains("messages_send") } }

        var id = TaskID()
        do {
            let (h, _) = make(recorder.probe)
            id = await h.startApproved("reply yes to the lunch invite")
            var flagged: [[String]] = []
            await drive(h, id, "first run") { p in
                if isSend(p) { flagged.append(p.flaggedProvenance) }
                return isSend(p) ? .approve : nil
            }
            #expect(!flagged.isEmpty && flagged.allSatisfy { $0.contains(flag) }, "flagged before any crash")
        }

        var checked = 0
        for (index, point) in recorder.snapshots.enumerated() {
            try recorder.restore(point.dir)
            guard let file = AuditStore(root: tasks).loadTask(id), file.state.wasLive, file.approved else { continue }
            let label = "point \(index) \(point.name)"
            let (h, _) = make(nil)
            #expect(await h.engine.restoreInterrupted() == [id], "\(label)")
            h.engine.resumeInterrupted(id)
            var seen: [[String]] = []
            await drive(h, id, "\(label) resumed") { p in
                if p.choices.contains("Send it now") { return .choice("Send it now") }
                if isSend(p) { seen.append(p.flaggedProvenance); return .approve }
                return nil
            }
            #expect(seen.allSatisfy { $0.contains(flag) }, "\(label): \(seen)")
            if !seen.isEmpty { checked += 1 }
        }
        #expect(checked >= 5, "confirmations checked after \(checked) crash points")
    }
}

@MainActor @Suite(.timeLimit(.minutes(5))) struct ResumeRuleTests {
    /// An outward send with an unreadable effect, in flight at the crash.
    func crashDuringSend() async -> (TempDir, TaskID, URL) {
        let dir = TempDir()
        let recorder = CrashRecorder(base: dir.url.appendingPathComponent("crashes"),
                                     sources: [dir.folder("tasks"), dir.folder("Root")])
        let send = FakeTool("messages_send", effect: .outward)
        let model = TestModel([Turns.plan(apps: [nil], effects: [.outward], toolsets: ["mail"],
                                          postconditions: [["kind": "mailInSent", "messageID": "m-1"]]),
                               Turns.call("messages_send", ["to": "sam@example.com", "text": "On my way"])],
                              whenExhausted: { _ in Turns.doneTurn() })
        let h = Harness(model: model, tools: [send], dir: dir, writeProbe: recorder.probe)
        let id = await h.startApproved("tell Sam I'm on my way")
        await h.until("confirm") { h.state(id) == .awaitingUser(.confirmation) }
        h.engine.answer(.approve, for: id)
        await h.until("sent") { send.finished == 1 }
        h.engine.stop(id)
        let point = recorder.snapshots.first { $0.name == "intent.written" }!
        try? recorder.restore(point.dir)
        return (dir, id, point.dir)
    }

    @Test func aNonIdempotentCallInFlightAsksAndItWasSentVerifiesWithoutSending() async {
        let (dir, id, _) = await crashDuringSend()
        let send = FakeTool("messages_send", effect: .outward)
        let h = Harness(model: TestModel([], whenExhausted: { _ in Turns.doneTurn() }), tools: [send], dir: dir)
        #expect(await h.engine.restoreInterrupted() == [id])
        h.engine.resumeInterrupted(id)
        await h.until("asks") { h.state(id) == .awaitingUser(.question) }
        let pending = h.snapshot(id)?.pending
        #expect(pending?.prompt == "I may have sent this before qalm quit. Check Sent, then choose.")
        #expect(pending?.choices == ["It was sent", "Send it now"])
        h.engine.answer(.choice("It was sent"), for: id)
        await h.until("done") { h.state(id)?.isFinished == true }
        #expect(h.state(id) == .done(.succeeded))
        #expect(send.runs == 0, "never retried blind")
    }

    @Test func sendItNowRunsTheCallOnceAfterConfirmingAgain() async {
        let (dir, id, _) = await crashDuringSend()
        let send = FakeTool("messages_send", effect: .outward)
        let h = Harness(model: TestModel([], whenExhausted: { _ in Turns.doneTurn() }), tools: [send], dir: dir)
        await h.engine.restoreInterrupted()
        h.engine.resumeInterrupted(id)
        await h.until("asks") { h.state(id) == .awaitingUser(.question) }
        h.engine.answer(.choice("Send it now"), for: id)
        await h.until("confirms the exact send again") { h.state(id) == .awaitingUser(.confirmation) }
        #expect(send.runs == 0)
        h.engine.answer(.approve, for: id)
        await h.until("sent") { send.finished == 1 }
        h.engine.stop(id)
        #expect(send.runs == 1)
        #expect(send.inputs.first?["to"]?.stringValue == "sam@example.com")
    }

    @Test func anIdempotentCallInFlightRunsAgainBeforeTheFreshConversation() async {
        let dir = TempDir()
        let recorder = CrashRecorder(base: dir.url.appendingPathComponent("crashes"), sources: [dir.folder("tasks"), dir.folder("Root")])
        let (h1, _, _, _, _) = makeScenarioHarness(.screenshots, dir: dir, probe: recorder.probe)
        for path in ResumeScenario.screenshots.before { dir.file("Root/" + path, path) }
        let id = await h1.startApproved("screens")
        await h1.until("done") { h1.state(id)?.isFinished == true }
        // The make-folder call in flight, before any folder existed.
        let point = recorder.snapshots.first { $0.name == "intent.written" }!
        try? recorder.restore(point.dir)
        let (h, model, _, maker, _) = makeScenarioHarness(.screenshots, dir: dir)
        await h.engine.restoreInterrupted()
        h.engine.resumeInterrupted(id)
        await h.until("finished") { h.state(id)?.isFinished == true }
        #expect(h.state(id) == .done(.succeeded))
        #expect(h.logTypes(id).contains("resume_rerun"))
        let brief = model.actRequests.first { ScenarioModel.stepID($0) == 2 }?.messages.first?["content"]?.stringValue ?? ""
        #expect(brief.contains("was run again"))
        #expect(maker.made.counts.count == 3 && maker.made.counts.values.allSatisfy { $0 == 1 })
    }

    /// The retry's not-run exit: the first attempt landed its line but reported a timeout, and
    /// during the back-off another task took the call's folder, so the retry did not run. The call
    /// did run: its intent is settled with its result, and a crash right after that exit (the disk
    /// copied when the result reaches the actor, before the step's next checkpoint) followed by a
    /// resume runs the effect exactly once.
    @Test func aCrashAfterTheRetrysNotRunExitRunsTheEffectOnce() async throws {
        let dir = TempDir()
        let root = dir.folder("Root"), tasks = dir.folder("tasks")
        let recorder = CrashRecorder(base: dir.url.appendingPathComponent("crashes"), sources: [tasks, root])
        let target = root.appendingPathComponent("log.txt")
        func make(_ gate: Latch?) -> (Harness, FlakyAppendTool) {
            let tool = FlakyAppendTool(gate: gate)
            let model = ScenarioModel(plan: Turns.planTurn(folders: [root.path]),
                                      call: { _ in
                                          FileManager.default.fileExists(atPath: target.path) ? nil : ("files_append", ["path": .string(target.path)])
                                      },
                                      outputs: { _, text in
                                          if text.contains("Not run") { recorder.probe("retry.notRun") }
                                          return [:]
                                      })
            let h = Harness(model: TestModel([]), tools: [tool], dir: dir, models: model)
            tool.changes.add(h.changes)
            return (h, tool)
        }

        let gate = Latch()
        let (h1, first) = make(gate)
        let id = await h1.startApproved("log a line")
        await h1.until("first attempt running") { first.runs.counts["run"] == 1 }
        // Another task asks for the folder; it gets it when the call's leases go back for the back-off.
        let other = TaskID(), wants: [ResourceKey: LeaseMode] = [.folder(target.path): .exclusive]
        let taken = h1.engine.locks.tryAcquire(wants, for: other)
        #expect(taken == .busy(.folder(target.path)), "the call holds its folder while it runs")
        h1.engine.locks.enqueue(wants, for: other)
        gate.open()
        await h1.until("the retry waits for the folder") { h1.state(id) == .waiting(.resourceBusy) }
        for waiter in h1.engine.locks.release(other) { h1.engine.parked.removeValue(forKey: waiter)?.resume(returning: true) }
        await drive(h1, id, "first run finished")
        #expect(h1.logTypes(id).contains("late_lease") && first.runs.counts["run"] == 1, "the retry was not run")

        let crash = try #require(recorder.snapshots.first)
        try recorder.restore(crash.dir)
        #expect(AuditStore(root: tasks).loadIntent(id) == nil, "the intent records that the call ran")
        #expect(try String(contentsOf: target, encoding: .utf8) == "line\n")
        let (h, again) = make(nil)
        #expect(await h.engine.restoreInterrupted() == [id])
        h.engine.resumeInterrupted(id)
        await drive(h, id, "resumed and finished")
        #expect(h.state(id) == .done(.succeeded), "\(h.snapshot(id)?.summary ?? "")")
        #expect(!h.logTypes(id).contains("resume_rerun") && again.runs.counts.isEmpty, "the call that ran is not run again")
        #expect(try String(contentsOf: target, encoding: .utf8) == "line\n", "the effect landed exactly once")
    }

    @Test func interactiveTasksNeverResumeByThemselvesAndAQuitOffersResume() async {
        let dir = TempDir()
        let gate = Latch()
        let slow = FakeTool("files_touch", effect: .localReversible, gate: gate)
        let h = Harness(model: TestModel([Turns.plan(apps: [nil], toolsets: ["files"],
                                                     postconditions: [["kind": "fileExists", "path": "/nonexistent/x"]]),
                                          Turns.call("files_touch")]), tools: [slow], dir: dir)
        let id = await h.startApproved()
        await h.until("touching") { slow.runs == 1 }
        h.engine.interruptAll()             // qalm quits
        #expect(h.state(id) == .done(.interrupted))
        #expect(h.snapshot(id)?.canResume == true)
        gate.open()

        let h2 = Harness(model: TestModel([]), dir: dir)
        #expect(await h2.engine.restoreInterrupted() == [id])
        #expect(h2.snapshot(id)?.state == .done(.interrupted), "not resumed by itself")
        #expect(h2.notices.shown.count == 1)
        // A second launch does not notify again.
        let h3 = Harness(model: TestModel([]), dir: dir)
        #expect(await h3.engine.restoreInterrupted() == [id])
        #expect(h3.notices.shown.isEmpty)
    }

    @Test func aTaskCutOffBeforeApprovalIsInterruptedWithoutResume() async {
        let dir = TempDir()
        let h = Harness(model: TestModel([Turns.plan()]), dir: dir)
        let id = h.engine.submit(instruction: "x")
        await h.until("plan card") { h.state(id) == .awaitingStart }
        let h2 = Harness(model: TestModel([]), dir: dir)
        #expect(await h2.engine.restoreInterrupted().isEmpty)
        let file = AuditStore(root: dir.url.appendingPathComponent("tasks")).loadTask(id)
        #expect(file?.state == .done && file?.detail == "interrupted" && file?.resumable == false)
        h.engine.stop(id)
    }

    @Test func taskJsonCarriesTheSchemaPlanStatusesBudgetsAndSubmission() async throws {
        let dir = TempDir()
        let (h, _, _, _, _) = makeScenarioHarness(.screenshots, dir: dir)
        for path in ResumeScenario.screenshots.before { dir.file("Root/" + path, path) }
        let id = h.engine.submit(AutopilotSubmission(instruction: "screens", entry: .hotkey))
        await h.until("card") { h.state(id) == .awaitingStart }
        h.engine.approvePlan(id)
        await h.until("done") { h.state(id)?.isFinished == true }
        let store = AuditStore(root: dir.url.appendingPathComponent("tasks"))
        let raw = try JSON.parse(Data(contentsOf: store.taskFileURL(for: id)))
        #expect(raw["schema"]?.stringValue == "qalm.task/3")
        let file = try #require(store.loadTask(id))
        #expect(file.submission.entry == .hotkey && file.state == .done && file.detail == "succeeded")
        #expect(file.plan?.steps.map(\.status) == ["verified", "verified", "verified"])
        #expect(file.budgets.toolRounds == 3 && file.budgets.maxRounds > 0)
        #expect(file.commitments != nil)
        #expect(store.loadBlackboard(id)?["shots"] != nil)
        // One conversation file per step, each starting with its header line.
        for step in 1...3 {
            let lines = store.conversationLines(for: id, step: step)
            #expect(lines.first?["type"]?.stringValue == "start")
            #expect(lines.contains { $0["role"]?.stringValue == "assistant" })
        }
        #expect(store.loadIntent(id) == nil, "intent cleared")
    }

    @Test func conversationsAreRedactedAndKeepNoImages() async {
        let dir = TempDir()
        let leaky = FakeTool("files_peek") { _ in AutopilotToolOutput(content: "card 4111 1111 1111 1111 on file") }
        let h = Harness(model: TestModel([Turns.plan(apps: [nil], effects: [.read], toolsets: ["files"]), Turns.call("files_peek"),
                                          Turns.done()]), tools: [leaky], dir: dir)
        let id = await h.startApproved()
        await h.until("done") { h.state(id)?.isFinished == true }
        let text = (try? String(contentsOf: AuditStore(root: dir.url.appendingPathComponent("tasks")).conversationURL(for: id, step: 1),
                                encoding: .utf8)) ?? ""
        #expect(!text.isEmpty && !text.contains("4111 1111 1111 1111"))
        #expect(AutopilotEngine.withoutImages(["type": "image", "source": ["data": "AAAA"]]) == ["type": "image", "omitted": true])
    }
}

@Suite struct CheckpointDurabilityTests {
    func file(_ id: TaskID, state: TaskFile.State, approved: Bool = true) -> TaskFile {
        let step = TaskFile.Step(id: 1, title: "Step 1", app: nil, tier: 1, surface: "native", effect: "localReversible",
                                 asksConfirmation: false, actionClass: "write.local", dependsOn: [],
                                 postcondition: .fileExists(path: "/x", minSize: nil, sha256: nil), status: "pending", site: nil,
                                 toolset: "files", produces: [])
        return TaskFile(id: id.rawValue, submission: AutopilotSubmission(instruction: "x"), instruction: "x", state: state, detail: nil,
                        interactive: true, resumable: false, resumeNotified: false, approved: approved,
                        plan: TaskFile.Plan(steps: [step], scope: TaskFile.Scope(apps: [], folders: [], maxEffect: "localReversible",
                                                                                 allowedRoots: [], sites: [], commitments: nil),
                                            assumptions: [], budgetProfile: "quick", revision: 0),
                        currentStep: 0, stepSummaries: [:], heldConditions: [:], journalStart: [:], conversations: [:], commitments: nil,
                        grantsUsed: [], budgets: TaskFile.Budgets(costUSD: 0.1, toolRounds: 2, activeSeconds: 3, inputTokens: 1, outputTokens: 1,
                                                                  cacheReadInputTokens: 0, cacheCreationInputTokens: 0, maxRounds: 25,
                                                                  maxActiveSeconds: 300, maxUSD: 0.5, dailyExtraUSD: 0),
                        clarifications: [], replans: 0, userSkipped: false, taintSources: [], summary: nil, resultLinks: [],
                        startedAt: Date(timeIntervalSince1970: 1_000), updatedAt: Date(timeIntervalSince1970: 1_000))
    }

    @Test func aPartialTempFileIsIgnoredAndTheLastCompleteWriteWins() throws {
        let dir = TempDir()
        let store = AuditStore(root: dir.folder("tasks"))
        let id = TaskID()
        store.saveTask(file(id, state: .running))
        // A crash in the middle of the next write: half of it in the temp file, never renamed.
        let next = try TaskFile.encoder().encode(file(id, state: .done))
        let partial = AtomicFile.partialURL(for: store.taskFileURL(for: id))
        try next.prefix(next.count / 2).write(to: partial)
        #expect(store.loadTask(id)?.state == .running)
        // The next complete write replaces both.
        store.saveTask(file(id, state: .paused))
        #expect(store.loadTask(id)?.state == .paused)
        #expect(!FileManager.default.fileExists(atPath: partial.path), "the temp file was renamed into place")
    }

    @Test func aTornTaskFileIsNotResumableAndATornJournalLineIsIgnored() throws {
        let dir = TempDir()
        let store = AuditStore(root: dir.folder("tasks"))
        let id = TaskID()
        try FileManager.default.createDirectory(at: store.directory(for: id), withIntermediateDirectories: true)
        try Data("{\"schema\": \"qalm.task/3\", \"id\":".utf8).write(to: store.taskFileURL(for: id))
        #expect(store.loadTask(id) == nil)

        let journalURL = store.journalURL(for: id)
        let journal = UndoJournal(fileURL: journalURL)
        journal.record(.created(URL(fileURLWithPath: "/tmp/a")))
        let handle = try FileHandle(forWritingTo: journalURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"seq\":1,\"phase\":\"pend".utf8))
        try handle.close()
        #expect(UndoJournal(fileURL: journalURL).entries == [.created(URL(fileURLWithPath: "/tmp/a"))])
    }

    @Test func pendingJournalEntriesSettleAgainstTheDisk() throws {
        let dir = TempDir()
        let a = dir.file("a.txt"), b = dir.url.appendingPathComponent("b.txt")
        let c = dir.file("c.txt"), d = dir.url.appendingPathComponent("d.txt")
        let url = dir.url.appendingPathComponent("journal.jsonl")
        // Two moves written ahead; only the first landed before the "crash".
        var lines = Data()
        for (seq, entry) in [(0, UndoEntry.moved(from: a, to: b)), (1, UndoEntry.moved(from: c, to: d))] {
            lines.append(try JSONEncoder().encode(UndoJournal.Line(seq: seq, phase: .pending, entry: entry)))
            lines.append(UInt8(ascii: "\n"))
        }
        try lines.write(to: url)
        try FileManager.default.moveItem(at: a, to: b)
        let journal = UndoJournal(fileURL: url)
        #expect(journal.pending.count == 2)
        #expect(journal.reconcile() == 2)
        #expect(journal.entries == [.moved(from: a, to: b)] && journal.pending.isEmpty)
        #expect(UndoJournal(fileURL: url).entries == [.moved(from: a, to: b)], "settled on disk")
    }

    @Test func pendingTrashMovesSettleByTheOriginalAndTheTrashFolder() throws {
        let dir = TempDir()
        let trash = dir.folder("Trash")
        let kept = dir.file("kept.txt"), gone = dir.file("gone.txt")
        let url = dir.url.appendingPathComponent("journal.jsonl")
        var lines = Data()
        for (seq, original) in [(0, kept), (1, gone)] {
            let pending = UndoJournal.Line(seq: seq, phase: .pending,
                                           entry: .moved(from: original, to: trash.appendingPathComponent(original.lastPathComponent)), trash: true)
            lines.append(try JSONEncoder().encode(pending))
            lines.append(UInt8(ascii: "\n"))
        }
        try lines.write(to: url)
        // The Trash renamed the second one on a clash; the first never moved.
        let landed = trash.appendingPathComponent("gone 2.txt")
        try FileManager.default.moveItem(at: gone, to: landed)
        let journal = UndoJournal(fileURL: url)
        #expect(journal.reconcile() == 2)
        #expect(journal.entries == [.moved(from: gone, to: landed)] && journal.pending.isEmpty)
        #expect(UndoJournal(fileURL: url).entries == [.moved(from: gone, to: landed)])
    }

    @Test func aJournaledEffectThatThrowsIsAbandoned() {
        let dir = TempDir()
        let url = dir.url.appendingPathComponent("journal.jsonl")
        let journal = UndoJournal(fileURL: url)
        struct Boom: Error {}
        #expect(throws: Boom.self) { try journal.journaled(.created(dir.url.appendingPathComponent("x"))) { throw Boom() } }
        #expect(journal.isEmpty && UndoJournal(fileURL: url).isEmpty)
    }
}

@MainActor @Suite(.timeLimit(.minutes(5))) struct V2FolderCompatibilityTests {
    @Test func aV2TaskFolderIsHistoryNotResumable() async throws {
        let dir = TempDir()
        let tasks = dir.folder("tasks")
        let id = TaskID()
        let folder = tasks.appendingPathComponent(id.rawValue)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = AuditLog(directory: folder)
        log.write("instruction", ["instruction": "move my screenshots"])
        log.write("tool_call", ["name": "files_move", "input": ["moves": []], "describe": "Move 2 items", "tier": 1,
                                "effect": "localReversible", "verdict": "allow"])
        // A v2 journal: bare UndoEntry lines.
        let a = dir.url.appendingPathComponent("a.png"), b = dir.url.appendingPathComponent("S/a.png")
        try (JSONEncoder().encode(UndoEntry.moved(from: a, to: b)) + Data("\n".utf8))
            .write(to: tasks.appendingPathComponent(id.rawValue).appendingPathComponent("journal.jsonl"))

        let h = Harness(model: TestModel([]), dir: dir)
        #expect(await h.engine.restoreInterrupted().isEmpty)
        let trashed = await h.engine.startHousekeeping().value
        #expect(trashed.isEmpty)
        _ = await h.engine.lastRestore?.value
        #expect(h.engine.tasks.isEmpty, "nothing to resume")
        h.engine.resumeInterrupted(id)
        #expect(h.engine.tasks.isEmpty)
        // Readable as history: the log ends interrupted and the step log reads it.
        #expect(log.records().last?["type"]?.stringValue == "finished")
        #expect(log.records().last?["outcome"]?.stringValue == "interrupted")
        #expect(await !h.engine.stepLog(for: id).isEmpty)
        // The v2 journal still reads, as applied entries.
        #expect(UndoJournal(fileURL: folder.appendingPathComponent("journal.jsonl")).entries == [.moved(from: a, to: b)])
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("task.json").path))
    }
}
