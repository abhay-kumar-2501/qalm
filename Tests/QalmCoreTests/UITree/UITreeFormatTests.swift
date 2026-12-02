import Foundation
import Testing
@testable import QalmCore

/// Wire formats (§0A.4): golden files byte for byte, N−1 migration, newer versions refused.
@Suite struct UITreeFormatTests {
    static let goldenTree = RawTree(epoch: "d7", nodes: [
        RawUINode(id: "d7:1", role: "main", flags: ["expanded"], key: "main||", extra: ["region": "content"]),
        RawUINode(id: "d7:2", parent: "d7:1", role: "link", name: "Hilfe – Kontakt", flags: ["focused"],
                  key: "link|Hilfe – Kontakt|main", extra: ["offsite": "help.example/de"]),
        RawUINode(id: "d7:3", parent: "d7:1", role: "field", name: "Email", value: "ana@example.com", flags: ["required"],
                  key: "field|Email|main>form[1]", extra: ["autocomplete": "email"]),
    ])

    static var goldenAdapter: SiteAdapter {
        var a = SiteAdapter(id: "stromio", version: 1, sites: ["stromio.example"])
        (a.signInPaths, a.signedInText, a.purchasePaths) = (["/login"], "Mein Konto", ["/kasse"])
        (a.commitWords, a.consentRejectName, a.background) = (["zahlungspflichtig bestellen"], "Ablehnen", "partial")
        a.entryPoints = ["bills": "/konto/rechnungen"]
        a.recipes = [SiteRecipe(name: "bill.latest", params: ["folder"], steps: [
            .init(open: "bills"), .init(act: "download", key: "link|Rechnung herunterladen|main>table>row[1]"),
        ], postcondition: .fileExists(path: "$folder/*.pdf", minSize: 1, sha256: nil))]
        return a
    }

    private func expectGolden(_ value: some Encodable, _ file: String) throws {
        let actual = String(decoding: try WireFormat.encode(value), as: UTF8.self)
        let golden = String(decoding: try fixture(file), as: UTF8.self)
        #expect(actual.trimmingCharacters(in: .whitespacesAndNewlines) == golden.trimmingCharacters(in: .whitespacesAndNewlines),
                "\(file) differs; actual:\n\(actual)")
    }

    @Test func aTreeEncodesToTheGoldenFile() throws {
        try expectGolden(Self.goldenTree, "uitree-golden.json")
        #expect(try RawTree.decode(try fixture("uitree-golden.json")) == Self.goldenTree)
    }

    @Test func anAdapterEncodesToTheGoldenFileAndRoundTrips() throws {
        try expectGolden(Self.goldenAdapter, "siteadapter-golden.json")
        #expect(try SiteAdapter.decode(try fixture("siteadapter-golden.json")) == Self.goldenAdapter)
    }

    @Test func aMinimalAdapterNeedsOnlyItsIdentity() throws {
        let json = #"{"format": "qalm.siteadapter/1", "id": "x", "version": 2, "sites": ["x.example"], "entryPoints": {"bills": "/b"}}"#
        let a = try SiteAdapter.decode(Data(json.utf8))
        #expect(a.entryPoints == ["bills": "/b"] && a.recipes.isEmpty && a.commitWords.isEmpty && a.signedInText == nil)
    }

    @Test func theNMinusOneTreeIsMigrated() throws {
        let tree = try RawTree.decode(try fixture("uitree-v0.json"))
        #expect(tree == RawTree(epoch: "0", nodes: [
            raw("1", nil, "window", "Export"),
            raw("2", "1", "button", "Share", flags: ["disabled"]),
            raw("3", "1", "field", "To", value: "ana@example.com"),
        ], truncated: true))
        #expect(tree.format == "qalm.uitree/1")
    }

    @Test func newerAndUnknownFormatsAreRefused() {
        func tree(_ format: String) -> Data { Data(#"{"format": "\#(format)", "epoch": "e", "nodes": [], "truncated": false}"#.utf8) }
        #expect(throws: UITreeError.newerFormat("qalm.uitree/2")) { try RawTree.decode(tree("qalm.uitree/2")) }
        #expect(throws: UITreeError.unsupportedFormat("qalm.other/1")) { try RawTree.decode(tree("qalm.other/1")) }
        #expect(throws: UITreeError.unsupportedFormat("")) { try RawTree.decode(Data(#"{"nodes": []}"#.utf8)) }
        func adapter(_ format: String) -> Data { Data(#"{"format": "\#(format)", "id": "x", "version": 1, "sites": []}"#.utf8) }
        #expect(throws: UITreeError.newerFormat("qalm.siteadapter/2")) { try SiteAdapter.decode(adapter("qalm.siteadapter/2")) }
        #expect(throws: UITreeError.unsupportedFormat("qalm.siteadapter/0")) { try SiteAdapter.decode(adapter("qalm.siteadapter/0")) }
    }

    @Test func aNodeMayOmitExtraAndDuplicateIdsKeepTheFirst() throws {
        let json = #"{"format": "qalm.uitree/1", "epoch": "e", "truncated": false, "nodes": [{"id": "1", "role": "button", "name": "A", "flags": [], "key": "k"}, {"id": "1", "role": "button", "name": "B", "flags": [], "key": "k"}]}"#
        let tree = try RawTree.decode(Data(json.utf8))
        #expect(tree.nodes.first?.extra == [:] && tree.uniqued().nodes.map(\.name) == ["A"])
    }

    @Test func errorsReadAsPlainSentences() {
        #expect(UITreeError.pageChanged(3, newTree: "rev 4").localizedDescription == "The page changed. Here is the new page.\nrev 4")
        #expect(UITreeError.stale(3).localizedDescription == "That item is no longer there. Read again to find it.")
        #expect(UITreeError.newerFormat("qalm.uitree/2").localizedDescription.contains("newer version of qalm"))
    }

    @Test func actionsRoundTripAndNameThemselves() throws {
        let actions: [UIAction] = [.press, .set("ana"), .increment(2), .custom(name: "download", value: nil), .cancel]
        let back = try JSONDecoder().decode([UIAction].self, from: try JSONEncoder().encode(actions))
        #expect(back == actions)
        #expect(actions.map(\.name) == ["press", "set", "increment", "download", "cancel"])
    }
}
