import QalmCore
import Testing
@testable import QalmIsland

@MainActor @Suite struct IslandVerbSignatureTests {
    @Test func registeredVerbsMatchTheSharedSignatureTable() throws {
        let h = IslandHarness()
        let feature = h.makeFeature()
        feature.start()
        defer { feature.stop() }
        let verbs = h.verbs.verbs(of: .island)
        #expect(verbs.map(\.id).sorted() == ["ambient.alert", "ambient.notify"])
        try VerbSignatureSync.check(verbs, prefix: "ambient.")
    }
}
