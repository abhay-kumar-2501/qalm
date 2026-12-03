import Foundation
import QalmCore
import Testing
@testable import QalmAutopilotTools

/// H1: Autopilot never opens, creates or renames to a file that can run code.
@MainActor @Suite struct CodeFileRefusalTests {
    let h = ToolHarness()
    static let riskyNames = ["run.terminal", "run.command", "run.tool", "run.sh", "run.zsh", "go.webloc", "go.inetloc",
                             "go.fileloc", "go.url", "profile.mobileconfig", "setup.pkg", "disk.dmg", "s.scpt",
                             "s.applescript", "w.workflow", "a.shortcut", "j.jar", "page.html", "img.svg", "x.webarchive",
                             "R.TeRmInAl", "notes.txt.command", "a.terminal\u{200B}", "notes\u{202E}lanimret.txt", "a.command."]

    @Test func documentsOpenRefusesEveryCodeRunningFile() async {
        let tool = h.tool("documents_open")
        for name in Self.riskyNames {
            let url = h.area.write(name, in: h.area.documents)
            let out = await h.run("documents_open", ["path": .string(url.path), "app": .null])
            // A trailing zero-width space is trimmed from the path, so that name is simply not found.
            #expect(out.isError && (out.content.contains("HANDOFF") || out.content.contains("NOT_FOUND")), "\(name.debugDescription)")
            #expect(tool.effect(for: ["path": .string(url.path)]) == .outward, "\(name.debugDescription)")
        }
        let app = h.area.documents.appendingPathComponent("Thing.bundle", isDirectory: true)
        try? FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let script = h.area.write("runme", in: h.area.documents, text: "#!/bin/sh\necho hi\n")
        let target = h.area.write("x.terminal", in: h.area.downloads)
        let link = h.area.documents.appendingPathComponent("doc.txt")
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        for url in [app, script, link] {
            let out = await h.run("documents_open", ["path": .string(url.path), "app": .null])
            #expect(out.isError && out.content.contains("HANDOFF"), "\(url.lastPathComponent)")
        }
        #expect(h.workspace.log.isEmpty)
    }

    @Test func documentsOpenRefusesScriptRunningApps() async {
        let doc = h.area.write("plan.md", in: h.area.documents)
        for app in ["com.apple.Terminal", "com.googlecode.iterm2", "com.apple.ScriptEditor2", "com.apple.automator.xpc.runner",
                    "com.apple.shortcuts", "com.apple.installer", "Terminal"] {
            let out = await h.run("documents_open", ["path": .string(doc.path), "app": .string(app)])
            #expect(out.isError && out.content.contains("HANDOFF"), "\(app)")
            #expect(h.tool("documents_open").effect(for: ["path": .string(doc.path), "app": .string(app)]) == .outward)
        }
        #expect(h.workspace.log.isEmpty)
        let ok = await h.run("documents_open", ["path": .string(doc.path), "app": .null])
        #expect(!ok.isError && h.workspace.log.count == 1)
        #expect(h.tool("documents_open").effect(for: ["path": .string(doc.path)]) == .localReversible)
    }

    @Test func writeTextRefusesEveryCodeRunningName() async {
        let web = ["page.html", "img.svg", "x.webarchive"]
        for name in Self.riskyNames where !web.contains(name) {
            let url = h.area.documents.appendingPathComponent(name)
            let out = await h.run("files_write_text", ["path": .string(url.path), "content": "#!/bin/sh\nrm -rf ~", "overwrite": false])
            #expect(out.isError && out.content.contains("CODE_FILE"), "\(name.debugDescription)")
            #expect(!h.area.exists(url))
        }
        // A saved web page may be written (opening it stays refused).
        for name in web {
            let out = await h.run("files_write_text", ["path": .string(h.area.documents.appendingPathComponent(name).path), "content": "<p>hi</p>", "overwrite": false])
            #expect(!out.isError, "\(name)")
        }
        h.journal.entries.withLock { $0.removeAll() }
        let inBundle = h.area.documents.appendingPathComponent("Evil.bundle/Contents/MacOS/Evil")
        let out = await h.run("files_write_text", ["path": .string(inBundle.path), "content": "x", "overwrite": false])
        #expect(out.isError && out.content.contains("CODE_FILE"))
        #expect(h.journal.all.isEmpty)
    }

    @Test func renameMoveCopyAndMakeFolderRefuseCodeRunningNames() async {
        let notes = h.area.write("notes.txt", in: h.area.documents)
        let rename = await h.run("files_rename", ["renames": [["path": .string(notes.path), "new_name": "notes.terminal"]]])
        #expect(rename.object["failed"]?.arrayValue?.first?["error"] == "CODE_FILE")
        #expect(h.area.exists(notes))
        let dmg = h.area.write("x.dmg", in: h.area.downloads)
        let retype = await h.run("files_rename", ["renames": [["path": .string(dmg.path), "new_name": "x.command"]]])
        #expect(retype.object["failed"]?.arrayValue?.first?["error"] == "CODE_FILE")
        let disguise = await h.run("files_rename", ["renames": [["path": .string(dmg.path), "new_name": "gmd\u{202E}.dmg"]]])
        // A bidi override is already an invalid name; either refusal keeps the file as it was.
        #expect(["CODE_FILE", "INVALID_NAME"].contains(disguise.object["failed"]?.arrayValue?.first?["error"]?.stringValue ?? ""))
        #expect(h.area.exists(dmg))
        let bundle = h.area.documents.appendingPathComponent("Stuff.workflow", isDirectory: true)
        try? FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let intoBundle = await h.run("files_move", ["moves": [["source": .string(dmg.path), "destination_folder": .string(bundle.path)]]])
        #expect(intoBundle.object["failed"]?.arrayValue?.first?["error"] == "CODE_FILE")
        let folder = await h.run("files_make_folder", ["paths": [.string(h.area.documents.appendingPathComponent("B.bundle").path)]])
        #expect(folder.object["failed"]?.arrayValue?.first?["error"] == "CODE_FILE")
        #expect(h.area.names(in: h.area.documents) == ["Stuff.workflow", "notes.txt"])
        #expect(h.area.names(in: bundle).isEmpty)
        #expect(h.journal.all.isEmpty)
    }

    /// Tidying Downloads: an existing installer keeps its own extension when renamed, moved or copied.
    @Test func anExistingRiskyFileMayBeTidiedUnderItsOwnType() async throws {
        let dmg = h.area.write("Installer.dmg", in: h.area.downloads)
        try "https://example.com".withCString { value in
            #expect(setxattr(dmg.path, "com.apple.quarantine", value, strlen(value), 0, 0) == 0)
        }
        let rename = await h.run("files_rename", ["renames": [["path": .string(dmg.path), "new_name": "Setup.DMG"]]])
        #expect(rename.object["failed"]?.arrayValue?.isEmpty == true)
        let renamed = h.area.downloads.appendingPathComponent("Setup.DMG")
        let installers = h.area.downloads.appendingPathComponent("Installers").path
        let move = await h.run("files_move", ["moves": [["source": .string(renamed.path), "destination_folder": .string(installers)]]])
        #expect(move.object["failed"]?.arrayValue?.isEmpty == true)
        let moved = h.area.downloads.appendingPathComponent("Installers/Setup.DMG")
        let copy = await h.run("files_copy", ["copies": [["source": .string(moved.path), "destination_folder": .string(h.area.documents.path)]]])
        #expect(copy.object["failed"]?.arrayValue?.isEmpty == true)
        // The copy keeps the quarantine flag, so no unquarantined installer appears.
        let copied = h.area.documents.appendingPathComponent("Setup.DMG")
        #expect(getxattr(copied.path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
    }

    @Test func xmlFeedsMayBeSavedButMailAndXSLTMayNot() async {
        for name in ["data.xml", "feed.rss", "feed.atom"] {
            let url = h.area.documents.appendingPathComponent(name)
            let out = await h.run("files_write_text", ["path": .string(url.path), "content": "<a/>", "overwrite": false])
            #expect(!out.isError, "\(name)")
            let open = await h.run("documents_open", ["path": .string(url.path), "app": .null])
            #expect(open.isError && open.content.contains("HANDOFF"), "\(name)")
        }
        for name in ["msg.eml", "style.xslt", "host.rdp", "screen.vncloc"] {
            let out = await h.run("files_write_text", ["path": .string(h.area.documents.appendingPathComponent(name).path), "content": "x", "overwrite": false])
            #expect(out.isError && out.content.contains("CODE_FILE"), "\(name)")
            let seeded = h.area.write("seed-" + name, in: h.area.documents)
            let open = await h.run("documents_open", ["path": .string(seeded.path), "app": .null])
            #expect(open.isError && open.content.contains("HANDOFF"), "\(name)")
        }
        #expect(h.workspace.log.isEmpty)
    }

    @Test func moreScriptRunnersAreRefusedWhateverTheCase() async {
        let doc = h.area.write("plan.md", in: h.area.documents)
        for app in ["ORG.PYTHON.PythonLauncher", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "com.mitchellh.ghostty",
                    "org.alacritty", "com.apple.JarLauncher", "Ghostty.app"] {
            let out = await h.run("documents_open", ["path": .string(doc.path), "app": .string(app)])
            #expect(out.isError && out.content.contains("HANDOFF"), "\(app)")
        }
        #expect(h.workspace.log.isEmpty)
    }

    @Test func anAppThatTakesScriptsAsShellOrViewerIsARunner() {
        let terminal: [String: Any] = ["CFBundleDocumentTypes": [["CFBundleTypeRole": "Shell", "LSItemContentTypes": ["public.unix-executable"]]]]
        let launcher: [String: Any] = ["CFBundleDocumentTypes": [["CFBundleTypeRole": "Viewer", "CFBundleTypeExtensions": ["py"]]]]
        let editor: [String: Any] = ["CFBundleDocumentTypes": [["CFBundleTypeRole": "Editor", "LSItemContentTypes": ["public.shell-script", "public.python-script"]]]]
        let viewer: [String: Any] = ["CFBundleDocumentTypes": [["CFBundleTypeRole": "Viewer", "LSItemContentTypes": ["public.jpeg", "com.adobe.pdf"]]]]
        #expect(DocumentsOpenTool.declaresRunnerRole(terminal) && DocumentsOpenTool.declaresRunnerRole(launcher))
        #expect(!DocumentsOpenTool.declaresRunnerRole(editor) && !DocumentsOpenTool.declaresRunnerRole(viewer))
        #expect(!DocumentsOpenTool.declaresRunnerRole([:]))
    }

    /// Only bundle types in a folder name count: three.js and Next.js are ordinary folders.
    @Test func scriptLikeFolderNamesAreFineButBundlesAreNot() async {
        for folder in ["three.js", "Next.js", "site.html", "py.py"] {
            let url = h.area.documents.appendingPathComponent("\(folder)/notes.txt")
            let made = await h.run("files_make_folder", ["paths": [.string(url.deletingLastPathComponent().path)]])
            #expect(made.object["failed"]?.arrayValue?.isEmpty == true, "\(folder)")
            let out = await h.run("files_write_text", ["path": .string(url.path), "content": "x", "overwrite": false])
            #expect(!out.isError, "\(folder)")
        }
        let src = h.area.write("src/a.txt", in: h.area.documents).deletingLastPathComponent()
        let toJS = await h.run("files_rename", ["renames": [["path": .string(src.path), "new_name": "lib.js"]]])
        #expect(toJS.object["failed"]?.arrayValue?.isEmpty == true)
        for folder in ["Foo.framework", "Bar.plugin", "Baz.pkg"] {
            let out = await h.run("files_write_text", ["path": .string(h.area.documents.appendingPathComponent("\(folder)/x.txt").path), "content": "x", "overwrite": false])
            #expect(out.isError && out.content.contains("CODE_FILE"), "\(folder)")
        }
    }

    @Test func aBrowserIsHandedOnlyPassiveDocuments() async {
        let browsers = ["com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.canary",
                        "org.mozilla.firefox", "org.mozilla.nightly", "com.microsoft.edgemac.Beta", "com.brave.Browser.nightly",
                        "company.thebrowser.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "com.kagi.kagimacOS",
                        "com.duckduckgo.macos.browser", "Safari", "Google Chrome.app"]
        let risky = [h.area.write("letter.rtf", in: h.area.documents), h.area.write("sheet.docx", in: h.area.documents),
                     h.area.write("notes", in: h.area.documents, text: "plain words"), h.area.documents.appendingPathComponent("Folder")]
        try? FileManager.default.createDirectory(at: risky[3], withIntermediateDirectories: true)
        for app in browsers {
            for url in risky {
                let out = await h.run("documents_open", ["path": .string(url.path), "app": .string(app)])
                #expect(out.isError && out.content.contains("HANDOFF"), "\(url.lastPathComponent) with \(app)")
                #expect(h.tool("documents_open").effect(for: ["path": .string(url.path), "app": .string(app)]) == .outward)
            }
        }
        #expect(h.workspace.log.isEmpty)
        for name in ["report.pdf", "photo.JPG", "notes.txt", "readme.md", "data.csv"] {
            let url = h.area.write(name, in: h.area.documents, text: "plain")
            let out = await h.run("documents_open", ["path": .string(url.path), "app": "com.google.Chrome"])
            #expect(!out.isError, "\(name)")
        }
        #expect(h.workspace.log.count == 5)
        // A plain .txt carrying markup is refused in any app.
        let page = h.area.write("page.txt", in: h.area.documents, text: "<script>alert(1)</script>")
        let out = await h.run("documents_open", ["path": .string(page.path), "app": .null])
        #expect(out.isError && out.content.contains("HANDOFF"))
        #expect(h.workspace.log.count == 5)
    }

    /// An unlisted browser (Zen, LibreWolf, ...) is caught by its http/https URL scheme; an app
    /// that cannot be found is treated as a browser.
    @Test func anUnlistedOrUnknownAppIsJudgedByItsWebScheme() async {
        h.workspace.webBrowsers.withLock { $0.insert("app.zen-browser.zen") }
        let letter = h.area.write("letter.rtf", in: h.area.documents)
        let pdf = h.area.write("report.pdf", in: h.area.documents)
        for app in ["app.zen-browser.zen", "com.example.not-installed"] {
            let out = await h.run("documents_open", ["path": .string(letter.path), "app": .string(app)])
            #expect(out.isError && out.content.contains("HANDOFF"), "\(app)")
            #expect(h.tool("documents_open").effect(for: ["path": .string(letter.path), "app": .string(app)]) == .outward)
        }
        #expect(h.workspace.log.isEmpty)
        let zenPDF = await h.run("documents_open", ["path": .string(pdf.path), "app": "app.zen-browser.zen"])
        #expect(!zenPDF.isError)
        // A known non-browser app may open the same file.
        let textEdit = await h.run("documents_open", ["path": .string(letter.path), "app": "com.apple.TextEdit"])
        #expect(!textEdit.isError && h.workspace.log.count == 2)
    }

    /// With no app given, the file's default app decides: a browser gets passive documents only.
    @Test func withNoAppTheDefaultBrowserGetsPassiveDocumentsOnly() async {
        h.workspace.browserDefaultExtensions.withLock { $0.formUnion(["rtf", "txt"]) }
        let letter = h.area.write("letter.rtf", in: h.area.documents)
        let out = await h.run("documents_open", ["path": .string(letter.path), "app": .null])
        #expect(out.isError && out.content.contains("HANDOFF"))
        #expect(h.tool("documents_open").effect(for: ["path": .string(letter.path)]) == .outward)
        #expect(h.workspace.log.isEmpty)
        let notes = h.area.write("notes.txt", in: h.area.documents, text: "plain")
        let ok = await h.run("documents_open", ["path": .string(notes.path), "app": .null])
        #expect(!ok.isError && h.workspace.log.count == 1)
        let doc = h.area.write("draft.docx", in: h.area.documents)
        let notBrowser = await h.run("documents_open", ["path": .string(doc.path), "app": .null])
        #expect(!notBrowser.isError && h.workspace.log.count == 2)
    }

    @Test func aWebSchemeInTheInfoPlistMarksABrowser() {
        let zen: [String: Any] = ["CFBundleURLTypes": [["CFBundleURLName": "Web site URL", "CFBundleURLSchemes": ["HTTP", "https"]]]]
        let mail: [String: Any] = ["CFBundleURLTypes": [["CFBundleURLSchemes": ["mailto", "message"]]]]
        #expect(SystemWorkspace.declaresWebScheme(zen))
        #expect(!SystemWorkspace.declaresWebScheme(mail) && !SystemWorkspace.declaresWebScheme([:]))
    }

    @Test func deniedAppsStripOnlyATrailingAppSuffix() {
        #expect(DeniedApps.isDenied("1Password.app") && !DeniedApps.isDenied("Pass.appwords"))
    }

    @Test func backupsArePrivate() async throws {
        let url = h.area.write("draft.txt", text: "old")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        let task = h.area.root.appendingPathComponent("task", isDirectory: true)
        let out = await h.tool("files_write_text").run(input: ["path": .string(url.path), "content": "new", "overwrite": true],
                                                       scope: AutopilotToolCallContext(taskID: TaskID(), scope: h.area.scope,
                                                                                       journal: h.journal, taskFolder: task))
        #expect(!out.isError)
        let backups = task.appendingPathComponent("backups")
        let mode = { (path: String) in (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) ?? -1 }
        #expect(mode(backups.path) == 0o700)
        guard case .modifiedFile(_, let backup)? = h.journal.all.first else { Issue.record("not journaled"); return }
        #expect(mode(backup.path) == 0o600)
        #expect(try backups.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }
}
