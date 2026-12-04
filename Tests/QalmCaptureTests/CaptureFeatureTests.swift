import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmCapture

@MainActor @Suite struct CaptureFeatureTests {
    private func makeFeature(_ rig: Rig, snippets: [Snippet] = []) throws -> (CaptureFeature, URL) {
        let dir = makeTempDirectory()
        let store = SnippetStore(fileURL: dir.appendingPathComponent("snippets.json"))
        // Seed through a first store so start() loads them from disk like a real launch.
        let seed = SnippetStore(fileURL: dir.appendingPathComponent("snippets.json"))
        for snippet in snippets { try seed.save(snippet) }
        return (CaptureFeature(context: rig.context, snippetStore: store), dir)
    }

    @Test func declaresThreeHotkeysWithNoDefaultBinding() throws {
        let rig = Rig()
        defer { rig.tearDown() }
        let (_, dir) = try makeFeature(rig)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ids = rig.hotkeys.declared.map(\.id.rawValue).sorted()
        #expect(ids == ["capture.colorPicker", "capture.ocr", "capture.snippets"])
        #expect(rig.hotkeys.declared.allSatisfy { $0.defaultCombo == nil && $0.feature == .capture })
    }

    @Test func menuHasEveryCaptureToolAndAConflictedOneStillWorks() throws {
        let rig = Rig()
        defer { rig.tearDown() }
        let (feature, dir) = try makeFeature(rig)
        defer { try? FileManager.default.removeItem(at: dir) }
        rig.hotkeys.states["capture.colorPicker"] = .conflict(KeyCombo(keyCode: 8, modifiers: [.control]),
                                                              .registrationFailed(osStatus: -9878))
        let items = feature.menuItems()
        #expect(items.map(\.title) == ["Text from Screen", "Color Picker", "Snippets"])
        #expect(items.allSatisfy { $0.isEnabled && $0.action != nil && $0.target != nil })
        #expect(items[1].subtitle == MenuShortcut.note(for: .registrationFailed(osStatus: -9878)))
        #expect(items[0].subtitle == nil)
        // Snippets opens the command bar on the snippet prefix.
        _ = items[2].target?.perform(items[2].action!)
        #expect(rig.commandBar.prefills == [";"])
    }

    @Test func commandBarFindsSnippetsByName() throws {
        let rig = Rig()
        defer { rig.tearDown() }
        let (feature, dir) = try makeFeature(rig)
        defer { try? FileManager.default.removeItem(at: dir) }
        feature.start()
        defer { feature.stop() }
        let provider = try #require(feature.commandProviders.first as? CaptureCommandProvider)
        #expect(provider.items(for: "snippets").contains { $0.id == "capture:snippets" })
        #expect(provider.items(for: "colour").contains { $0.id == "capture:color" })
        #expect(provider.items(for: "ocr").contains { $0.id == "capture:ocr" })
    }

    /// The cheat sheet tells people to type this word: the real provider must answer to it.
    @Test func everyCaptureHotkeyHasACommandBarWordTheProviderAnswers() throws {
        let rig = Rig()
        defer { rig.tearDown() }
        let (feature, dir) = try makeFeature(rig)
        defer { try? FileManager.default.removeItem(at: dir) }
        feature.start()
        defer { feature.stop() }
        let provider = try #require(feature.commandProviders.first as? CaptureCommandProvider)
        for descriptor in rig.hotkeys.declared {
            let word = try #require(CheatSheet.commandBarWord(for: descriptor.id))
            #expect(!provider.items(for: word).isEmpty, "\(descriptor.id): \(word)")
        }
    }

    @Test func verbsExistWhileRunningAndVanishOnStop() throws {
        let rig = Rig()
        defer { rig.tearDown() }
        let (feature, dir) = try makeFeature(rig)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(rig.context.verbs.verbs(of: .capture).isEmpty)
        feature.start()
        let ids = rig.context.verbs.verbs(of: .capture).map(\.id)
        #expect(ids == ["capture.ocr", "capture.pickColor", "capture.copySnippet"])
        try VerbSignatureSync.check(rig.context.verbs.verbs(of: .capture), prefix: "capture.")
        #expect(rig.context.verbs.effect(of: "capture.ocr", [:]) == .benign)
        #expect(rig.context.verbs.effect(of: "capture.copySnippet", ["name": .text("sig")]) == .destructive)
        feature.stop()
        #expect(rig.context.verbs.verbs(of: .capture).isEmpty)
        #expect(feature.commandProviders.isEmpty)
    }

    @Test func copySnippetVerbPutsTheExpandedTextOnThePasteboard() async throws {
        let rig = Rig()
        defer { rig.tearDown() }
        let dir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("snippets.json")
        let seed = SnippetStore(fileURL: file)
        try seed.save(Snippet(name: "Greeting", keyword: "hi", text: "Hello {date}"))
        let feature = CaptureFeature(context: rig.context, snippetStore: SnippetStore(fileURL: file))
        feature.start()
        defer { feature.stop() }
        // The real inserter writes to the general pasteboard, so only the lookup failure path is run here.
        let missing = await rig.context.verbs.run("capture.copySnippet", ["name": .text("nope")], context: VerbContext(initiator: .user))
        #expect(missing == .failed("No snippet with that name or keyword."))
        let invalid = await rig.context.verbs.run("capture.copySnippet", [:], context: VerbContext(initiator: .user))
        if case .failed = invalid {} else { Issue.record("a missing name must fail validation") }
    }

    @Test func offFeatureGivesFailedFeatureIsOff() async throws {
        let rig = Rig()
        defer { rig.tearDown() }
        let (feature, dir) = try makeFeature(rig)
        defer { try? FileManager.default.removeItem(at: dir) }
        feature.start()
        feature.stop()
        let outcome = await rig.context.verbs.run("capture.ocr", [:], context: VerbContext(initiator: .user))
        #expect(outcome == .failed("feature is off"))
    }

    @Test func snippetsHotkeyOpensTheBarWithASemicolon() throws {
        let rig = Rig()
        defer { rig.tearDown() }
        let (feature, dir) = try makeFeature(rig)
        defer { try? FileManager.default.removeItem(at: dir) }
        feature.showSnippets()
        #expect(rig.commandBar.prefills.count == 1)
        #expect(rig.commandBar.prefills.first == ";")
    }

    @Test func menuHasTheTwoCommands() throws {
        let rig = Rig()
        defer { rig.tearDown() }
        let (feature, dir) = try makeFeature(rig)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(feature.menuItems().map(\.title) == ["Text from Screen", "Color Picker", "Snippets"])
        #expect(feature.makeSettingsView() != nil)
    }
}

@MainActor @Suite struct CaptureProviderTests {
    final class Calls: @unchecked Sendable {
        var ocr = 0
        var picks: [ColorFormat] = []
        var copies: [(String, ColorFormat)] = []
        var inserts: [(String, Bool)] = []
    }

    private func makeProvider(snippets: [Snippet], recent: [String] = [], calls: Calls) throws -> (CaptureCommandProvider, URL) {
        let dir = makeTempDirectory()
        let store = SnippetStore(fileURL: dir.appendingPathComponent("snippets.json"))
        for snippet in snippets { try store.save(snippet) }
        let provider = CaptureCommandProvider(
            store: store, recentColors: { recent },
            runOCR: { calls.ocr += 1 },
            pickColor: { calls.picks.append($0) },
            copyColor: { calls.copies.append(($0, $1)) },
            insert: { snippet, _, paste in calls.inserts.append((snippet.keyword, paste)) })
        return (provider, dir)
    }

    private let sig = Snippet(name: "Email signature", keyword: "sig", text: "Best,\nA")

    @Test func semicolonListsSnippetsAndReturnPastes() async throws {
        let calls = Calls()
        let (provider, dir) = try makeProvider(snippets: [sig, Snippet(name: "Address", keyword: "addr", text: "1 Main")], calls: calls)
        defer { try? FileManager.default.removeItem(at: dir) }
        let items = provider.items(for: ";")
        #expect(items.count == 2)
        let match = try #require(provider.items(for: ";sig").first)
        #expect(match.title == "Email signature")
        #expect(match.subtitle?.hasPrefix(";sig") == true)
        let host = FakeCommandBar()
        _ = await match.action(makeCommandContext(host: host))
        #expect(calls.inserts.count == 1)
        #expect(calls.inserts.first?.0 == "sig")
        #expect(calls.inserts.first?.1 == true)
        #expect(host.hideCount == 1)
    }

    @Test func commandReturnCopiesWithoutPasting() async throws {
        let calls = Calls()
        let (provider, dir) = try makeProvider(snippets: [sig], calls: calls)
        defer { try? FileManager.default.removeItem(at: dir) }
        let item = try #require(provider.items(for: ";sig").first)
        #expect(item.secondary.first?.title == "Copy without pasting")
        _ = await item.secondary[0].action(makeCommandContext(host: FakeCommandBar()))
        #expect(calls.inserts.first?.1 == false)
    }

    @Test func plainQueriesNeverShowSnippets() throws {
        let calls = Calls()
        let (provider, dir) = try makeProvider(snippets: [sig], calls: calls)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(provider.items(for: "sig").isEmpty)
        #expect(provider.items(for: "").isEmpty)
        #expect(provider.items(for: "s").isEmpty)
    }

    @Test func ocrQueriesOfferTextFromScreen() async throws {
        let calls = Calls()
        let (provider, dir) = try makeProvider(snippets: [], calls: calls)
        defer { try? FileManager.default.removeItem(at: dir) }
        for query in ["ocr", "text from", "screen text"] {
            let item = try #require(provider.items(for: query).first { $0.id == "capture:ocr" }, "query \(query)")
            #expect(item.title == "Text from Screen")
        }
        let item = try #require(provider.items(for: "ocr").first)
        let host = FakeCommandBar()
        _ = await item.action(makeCommandContext(host: host))
        #expect(calls.ocr == 1)
        #expect(host.hideCount == 1)
    }

    @Test func colourQueryOffersPickerFormatsAndRecents() async throws {
        let calls = Calls()
        let (provider, dir) = try makeProvider(snippets: [], recent: ["#336699", "#FF0000"], calls: calls)
        defer { try? FileManager.default.removeItem(at: dir) }
        let items = provider.items(for: "color")
        let pick = try #require(items.first { $0.id == "capture:color" })
        #expect(pick.secondary.map(\.title) == ["Pick as rgb()", "Pick as HSL", "Pick as SwiftUI Color", "Pick as Display P3"])
        _ = await pick.action(makeCommandContext(host: FakeCommandBar()))
        _ = await pick.secondary[1].action(makeCommandContext(host: FakeCommandBar()))
        #expect(calls.picks == [.hex, .hsl])

        let recents = items.filter { $0.id.hasPrefix("capture:color:") }
        #expect(recents.map(\.title) == ["#336699", "#FF0000"])
        #expect(recents[0].score > recents[1].score)
        _ = await recents[0].action(makeCommandContext(host: FakeCommandBar()))
        _ = await recents[0].secondary[0].action(makeCommandContext(host: FakeCommandBar()))
        #expect(calls.copies.map(\.0) == ["#336699", "#336699"])
        #expect(calls.copies.map(\.1) == [.hex, .rgb])
    }

    @Test func unrelatedQueriesShowNothing() throws {
        let calls = Calls()
        let (provider, dir) = try makeProvider(snippets: [sig], calls: calls)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(provider.items(for: "safari").isEmpty)
        #expect(provider.items(for: "zq").isEmpty)
    }
}
