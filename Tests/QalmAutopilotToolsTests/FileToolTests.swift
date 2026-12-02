import AppKit
import CoreGraphics
import CoreText
import Foundation
import QalmCore
import Testing
@testable import QalmAutopilotTools

@MainActor @Suite struct FileToolTests {
    let h = ToolHarness()

    // MARK: Scope

    @Test func toolsRefuseEveryPathOutsideTheRoots() async {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString).txt")
        try? Data("x".utf8).write(to: outside)
        let hidden = h.area.write(".secret", text: "s")
        let inLibrary = h.area.write("Library/a.txt", in: h.area.documents)
        for url in [outside, hidden, inLibrary] {
            let read = await h.run("files_read_text", ["path": .string(url.path)])
            let move = await h.run("files_move", ["moves": [["source": .string(url.path), "destination_folder": .string(h.area.desktop.path)]]])
            let trash = await h.run("files_trash", ["paths": [.string(url.path)]])
            #expect(read.isError && read.content.contains("NOT_ALLOWED"), "read \(url.path)")
            #expect(move.object["failed"]?.arrayValue?.count == 1, "move \(url.path)")
            #expect(trash.object["failed"]?.arrayValue?.count == 1, "trash \(url.path)")
        }
        #expect(h.area.exists(outside) && h.area.exists(hidden) && h.area.exists(inLibrary))
        #expect(h.journal.all.isEmpty)
    }

    @Test func aSymlinkOutOfTheRootsIsNotFollowed() async {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("secret-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try? Data("top secret".utf8).write(to: target.appendingPathComponent("a.txt"))
        let link = h.area.desktop.appendingPathComponent("link")
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let result = await h.run("files_read_text", ["path": .string(link.appendingPathComponent("a.txt").path)])
        #expect(result.isError)
        #expect(!result.content.contains("top secret"))
    }

    // MARK: Read

    @Test func listReturnsVisibleItemsAndMarksThemUntrusted() async {
        h.area.write("b.txt")
        h.area.write("a.txt")
        h.area.write(".hidden")
        try? FileManager.default.createDirectory(at: h.area.desktop.appendingPathComponent("Folder"), withIntermediateDirectories: true)
        let out = await h.run("files_list", ["folder": .string(h.area.desktop.path), "limit": .null])
        let names = out.object["items"]?.arrayValue?.compactMap { $0["name"]?.stringValue }
        #expect(names == ["a.txt", "b.txt", "Folder"])
        #expect(out.untrusted)
        #expect(out.source?.hasPrefix("folder:") == true)
    }

    @Test func readTextGivesTheFirst200KBAndMarksItUntrusted() async {
        let big = String(repeating: "a", count: 300_000)
        let file = h.area.write("big.txt", text: big)
        let out = await h.run("files_read_text", ["path": .string(file.path)])
        #expect(out.untrusted && out.source?.contains("big.txt") == true)
        #expect(out.object["truncated"]?.boolValue == true)
        #expect(out.object["text"]?.stringValue?.utf8.count == 200 * 1024)
    }

    @Test func readTextRefusesBinaryFiles() async {
        let url = h.area.desktop.appendingPathComponent("bin.dat")
        try? Data([0x00, 0x01, 0x02, 0xFF]).write(to: url)
        let out = await h.run("files_read_text", ["path": .string(url.path)])
        #expect(out.isError && out.content.contains("not a text file"))
    }

    @Test func readTextTakesThePDFTitleAndText() async throws {
        let url = h.area.desktop.appendingPathComponent("scan0001.pdf")
        try await Task.detached { try Self.makePDF(at: url, title: "Invoice 2026-11", text: "Total due 120 EUR") }.value
        let out = await h.run("files_read_text", ["path": .string(url.path)])
        #expect(out.object["title"]?.stringValue == "Invoice 2026-11")
        #expect(out.object["text"]?.stringValue?.contains("Total due") == true)
        #expect(out.object["type"]?.stringValue == "pdf")
    }

    @Test func readTextConvertsRTF() async throws {
        let url = h.area.desktop.appendingPathComponent("notes.rtf")
        try await Task.detached {
            let attributed = NSAttributedString(string: "Action: call Sam")
            let data = try attributed.data(from: NSRange(location: 0, length: attributed.length),
                                           documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            try data.write(to: url)
        }.value
        let out = await h.run("files_read_text", ["path": .string(url.path)])
        #expect(out.object["text"]?.stringValue?.contains("call Sam") == true)
    }

    @Test func statReportsMissingAndPresentFiles() async {
        let file = h.area.write("a.txt", text: "hello")
        let present = await h.run("files_stat", ["path": .string(file.path)])
        #expect(present.object["exists"] == true && present.object["bytes"]?.intValue == 5)
        let missing = await h.run("files_stat", ["path": .string(h.area.desktop.appendingPathComponent("zz").path)])
        #expect(missing.object["exists"] == false)
    }

    @Test func searchBuildsAScreenshotPredicateAndFiltersToTheRoots() async {
        let inside = h.area.write("Screenshot 2026-11-03 at 10.00.00.png")
        let outside = FileHit(url: URL(fileURLWithPath: "/Users/other/Screenshot.png"), displayName: "Screenshot.png",
                              contentType: nil, modified: nil)
        h.searchHits = [FileHit(url: inside, displayName: inside.lastPathComponent, contentType: "public.png", modified: Date()), outside]
        let out = await h.run("files_search", ["query": .null, "kind": "screenshot", "folder": .null, "modified_after": .null,
                                               "modified_before": .null, "limit": .null])
        #expect(h.searchPredicates.first?.contains("kMDItemIsScreenCapture") == true)
        #expect(out.object["hits"]?.arrayValue?.count == 1)
        #expect(out.object["hits"]?.arrayValue?.first?["path"]?.stringValue == inside.path)
    }

    @Test func searchEscapesTheQueryInThePredicate() {
        let predicate = FilesSearchTool.predicate(query: "a\"b*", kind: "pdf")
        #expect(predicate.contains("a\\\"b\\*"))
        #expect(predicate.contains("com.adobe.pdf"))
    }

    // MARK: Create, move, rename, copy

    @Test func makeFolderJournalsEachNewFolderAndLeavesExistingOnes() async {
        let nested = h.area.desktop.appendingPathComponent("Screenshots/2026-11")
        let out = await h.run("files_make_folder", ["paths": [.string(nested.path), .string(h.area.documents.path)]])
        #expect(h.area.exists(nested))
        #expect(out.object["already_existed"]?.arrayValue?.count == 1)
        let created = h.journal.all.compactMap { entry -> String? in
            if case .created(let url) = entry { url.lastPathComponent } else { nil }
        }
        #expect(created == ["Screenshots", "2026-11"])
    }

    @Test func moveCreatesDestinationNeverOverwritesAndJournals() async throws {
        let a = h.area.write("a.png", text: "A")
        let b = h.area.write("b.png", text: "B")
        let folder = h.area.desktop.appendingPathComponent("Screenshots/2026-11", isDirectory: true)
        h.area.write("a.png", in: folder, text: "existing")
        let out = await h.run("files_move", ["moves": [["source": .string(a.path), "destination_folder": .string(folder.path)],
                                                        ["source": .string(b.path), "destination_folder": .string(folder.path)]]])
        #expect(out.object["moved"]?.arrayValue?.count == 2)
        #expect(h.area.names(in: folder) == ["a 2.png", "a.png", "b.png"])
        #expect(try String(contentsOf: folder.appendingPathComponent("a.png"), encoding: .utf8) == "existing")
        #expect(try String(contentsOf: folder.appendingPathComponent("a 2.png"), encoding: .utf8) == "A")
        let moves = h.journal.all.filter { if case .moved = $0 { true } else { false } }
        #expect(moves.count == 2)
    }

    @Test func moveRefusesAFolderIntoItselfAndAnAllowedRoot() async {
        let folder = h.area.desktop.appendingPathComponent("Folder", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let inner = await h.run("files_move", ["moves": [["source": .string(folder.path),
                                                          "destination_folder": .string(folder.appendingPathComponent("Sub").path)]]])
        #expect(inner.object["failed"]?.arrayValue?.count == 1)
        let root = await h.run("files_move", ["moves": [["source": .string(h.area.documents.path),
                                                         "destination_folder": .string(h.area.desktop.path)]]])
        #expect(root.object["failed"]?.arrayValue?.count == 1)
        #expect(h.area.exists(h.area.documents))
    }

    @Test func moveSkipsItemsAlreadyInTheDestination() async {
        let a = h.area.write("a.txt")
        let out = await h.run("files_move", ["moves": [["source": .string(a.path), "destination_folder": .string(h.area.desktop.path)]]])
        #expect(out.object["skipped"]?.arrayValue?.count == 1)
        #expect(h.journal.all.isEmpty)
    }

    @Test func renameKeepsClashesApartAndRejectsBadNames() async {
        let a = h.area.write("scan1.pdf")
        let b = h.area.write("scan2.pdf")
        let out = await h.run("files_rename", ["renames": [["path": .string(a.path), "new_name": "Invoice.pdf"],
                                                            ["path": .string(b.path), "new_name": "Invoice.pdf"],
                                                            ["path": .string(a.path), "new_name": "../evil"]]])
        #expect(h.area.names(in: h.area.desktop) == ["Invoice 2.pdf", "Invoice.pdf"])
        #expect(out.object["renamed"]?.arrayValue?.count == 2)
        #expect(out.object["failed"]?.arrayValue?.count == 1)
        let renames = h.journal.all.filter { if case .renamed = $0 { true } else { false } }
        #expect(renames.count == 2)
    }

    @Test func validNameRules() {
        for bad in ["", ".", "..", "a/b", "a:b", ".hidden", "line\nbreak"] { #expect(!FilesRenameTool.isValidName(bad), "\(bad)") }
        for good in ["a.pdf", "Invoice 2026-11.pdf", "Résumé.docx"] { #expect(FilesRenameTool.isValidName(good), "\(good)") }
    }

    @Test func copyJournalsTheNewCopy() async {
        let a = h.area.write("a.txt", text: "A")
        let out = await h.run("files_copy", ["copies": [["source": .string(a.path), "destination_folder": .string(h.area.documents.path)]]])
        #expect(out.object["copied"]?.arrayValue?.count == 1)
        #expect(h.area.exists(h.area.documents.appendingPathComponent("a.txt")) && h.area.exists(a))
        #expect(h.journal.all == [.created(h.area.documents.appendingPathComponent("a.txt"))])
    }

    // MARK: Zip

    private var realZip: FilesZipTool {
        FilesZipTool(services: FileServices(trash: h.trash, processes: SystemProcessRunner(), search: { _, _, _ in [] }))
    }

    @Test func zipUsesDittoAndProducesAnArchiveThatOpens() async throws {
        let folder = h.area.documents.appendingPathComponent("Project", isDirectory: true)
        h.area.write("notes.txt", in: folder, text: "hello zip")
        let out = await realZip.run(input: ["source": .string(folder.path), "destination_folder": .string(h.area.desktop.path), "name": .null],
                                    scope: callContext(h.area.scope, journal: h.journal))
        let zip = h.area.desktop.appendingPathComponent("Project.zip")
        #expect(!out.isError && h.area.exists(zip))
        #expect(h.journal.all == [.created(zip)])
        // `ditto -x -k` reads it back: a real archive with the parent folder kept.
        let extractTo = h.area.root.appendingPathComponent("unzipped", isDirectory: true)
        let result = try await SystemProcessRunner().run("/usr/bin/ditto", ["-x", "-k", zip.path, extractTo.path], standardInput: nil)
        #expect(result.status == 0)
        #expect(h.area.exists(extractTo.appendingPathComponent("Project/notes.txt")))
    }

    @Test func zipNeverOverwritesAnExistingArchive() async throws {
        let folder = h.area.documents.appendingPathComponent("Project", isDirectory: true)
        h.area.write("a.txt", in: folder)
        h.area.write("Project.zip", text: "old")
        _ = await realZip.run(input: ["source": .string(folder.path), "destination_folder": .string(h.area.desktop.path), "name": .null],
                              scope: callContext(h.area.scope, journal: h.journal))
        #expect(h.area.names(in: h.area.desktop) == ["Project 2.zip", "Project.zip"])
        #expect(try String(contentsOf: h.area.desktop.appendingPathComponent("Project.zip"), encoding: .utf8) == "old")
    }

    // MARK: Trash and bulk

    @Test func trashGoesThroughTheTrashServiceAndIsJournaled() async {
        let a = h.area.write("old.txt")
        let out = await h.run("files_trash", ["paths": [.string(a.path)]])
        #expect(out.object["trashed"]?.arrayValue?.count == 1)
        #expect(!h.area.exists(a) && h.area.names(in: h.area.trashFolder) == ["old.txt"])
        #expect(h.journal.all == [.moved(from: a, to: h.area.trashFolder.appendingPathComponent("old.txt"))])
    }

    @Test func trashAlwaysAsksAndThereIsNoDeleteTool() {
        let tool = h.tool("files_trash")
        #expect(tool.effect == .destructive && tool.effect(for: ["paths": []]) == .destructive)
        #expect(!h.tools.map(\.name).contains { $0.contains("delete") || $0.contains("remove") })
    }

    @Test func bulkOperationsOverFiftyItemsRaiseTheClass() {
        let many = JSON.array((0..<51).map { _ in ["source": "/a", "destination_folder": "/b"] })
        let few = JSON.array((0..<50).map { _ in ["source": "/a", "destination_folder": "/b"] })
        #expect(h.tool("files_move").effect(for: ["moves": many]) == .destructive)
        #expect(h.tool("files_move").effect(for: ["moves": few]) == .localReversible)
        #expect(h.tool("files_copy").effect(for: ["copies": many]) == .destructive)
        let renames = JSON.array((0..<51).map { _ in ["path": "/a", "new_name": "b"] })
        #expect(h.tool("files_rename").effect(for: ["renames": renames]) == .destructive)
    }

    @Test func describeIsOneReadableSentence() {
        let moves = JSON.array([["source": "/a/1.png", "destination_folder": "/Desktop/Screenshots/2026-11"],
                                ["source": "/a/2.png", "destination_folder": "/Desktop/Screenshots/2026-11"]])
        #expect(h.tool("files_move").describe(input: ["moves": moves]) == "Move 2 items into /Desktop/Screenshots/2026-11")
        #expect(h.tool("files_trash").describe(input: ["paths": ["/a/x.txt", "/a/y.txt"]]) == "Move 2 items to the Trash: x.txt, y.txt")
    }

    @Test func aBatchStopsWhenTheTaskIsCancelled() async {
        let files = (0..<20).map { h.area.write("f\($0).txt") }
        let moves = JSON.array(files.map { ["source": .string($0.path), "destination_folder": .string(h.area.documents.path)] })
        let tool = h.tool("files_move")
        let ctx = callContext(h.area.scope, journal: h.journal)
        let task = Task { await tool.run(input: ["moves": moves], scope: ctx) }
        task.cancel()
        _ = await task.value
        #expect(h.journal.all.count < 20)
    }

    // MARK: Fixtures

    nonisolated static func makePDF(at url: URL, title: String, text: String) throws {
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        let info: [CFString: Any] = [kCGPDFContextTitle: title]
        guard let context = CGContext(url as CFURL, mediaBox: &box, info as CFDictionary) else { throw CocoaError(.fileWriteUnknown) }
        context.beginPDFPage(nil)
        let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14)])
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0),
                                             CGPath(rect: box.insetBy(dx: 20, dy: 20), transform: nil), nil)
        CTFrameDraw(frame, context)
        context.endPDFPage()
        context.closePDF()
    }
}

// MARK: - files_write_text (phase 2b)

@MainActor @Suite struct FileWriteTextTests {
    let h = ToolHarness()

    func context(taskFolder: URL?) -> AutopilotToolCallContext {
        AutopilotToolCallContext(taskID: TaskID(), scope: h.area.scope, journal: h.journal, taskFolder: taskFolder)
    }

    @Test func aNewFileIsWriteLocalAndJournaledAsCreated() async throws {
        let url = h.area.desktop.appendingPathComponent("notes.txt")
        let tool = h.tool("files_write_text")
        let input: JSON = ["path": .string(url.path), "content": "hello", "overwrite": false]
        #expect(tool.actionClass(for: input) == .writeLocal)
        let out = await tool.run(input: input, scope: context(taskFolder: nil))
        #expect(!out.isError && (try? String(contentsOf: url, encoding: .utf8)) == "hello")
        #expect(h.journal.all == [.created(url)])
        guard case .fileExists(_, _, let sha)? = tool.postcondition(input: input, output: out) else { Issue.record("no check"); return }
        #expect(sha?.count == 64)
    }

    @Test func replacingNeedsOverwriteAndKeepsABackupInTheTaskFolder() async throws {
        let url = h.area.write("draft.txt", text: "old")
        let task = h.area.root.appendingPathComponent("task", isDirectory: true)
        let tool = h.tool("files_write_text")
        let refused = await tool.run(input: ["path": .string(url.path), "content": "new", "overwrite": false], scope: context(taskFolder: task))
        #expect(refused.isError && (try? String(contentsOf: url, encoding: .utf8)) == "old")
        let input: JSON = ["path": .string(url.path), "content": "new", "overwrite": true]
        #expect(tool.actionClass(for: input) == .writeOverwrite)
        let out = await tool.run(input: input, scope: context(taskFolder: task))
        #expect(!out.isError && (try? String(contentsOf: url, encoding: .utf8)) == "new")
        guard case .modifiedFile(let original, let backup)? = h.journal.all.first else { Issue.record("not journaled"); return }
        #expect(original == url && backup.path.hasPrefix(task.path) && (try? String(contentsOf: backup, encoding: .utf8)) == "old")
    }

    @Test func withoutABackupNothingIsReplaced() async {
        let url = h.area.write("keep.txt", text: "keep")
        let out = await h.tool("files_write_text").run(input: ["path": .string(url.path), "content": "x", "overwrite": true],
                                                       scope: context(taskFolder: nil))
        #expect(out.isError && out.content.contains("NO_BACKUP") && (try? String(contentsOf: url, encoding: .utf8)) == "keep")
    }

    @Test func outsideTheRootsIsRefused() async {
        let out = await h.run("files_write_text", ["path": "/etc/hosts", "content": "x", "overwrite": true])
        #expect(out.isError && out.content.contains("NOT_ALLOWED"))
    }
}
