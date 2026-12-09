import Foundation
import QalmCore
import Testing
@testable import QalmLauncher

struct QuicklinkTemplateTests {
    private func expand(_ template: String, _ args: String) -> String? {
        try? QuicklinkTemplate.expand(template, arguments: args).get().absoluteString
    }

    @Test func queryIsTheWholeArgumentText() {
        #expect(expand("https://github.com/search?q={query}", "swift testing") == "https://github.com/search?q=swift%20testing")
        #expect(expand("https://x.test/?q={query}", "  padded  ") == "https://x.test/?q=padded")
        #expect(expand("https://x.test/?q={query}", "") == "https://x.test/?q=")
    }

    @Test func numberedPlaceholdersAreSingleWords() {
        #expect(expand("https://x.test/{1}/{2}?r={3}", "apple swift") == "https://x.test/apple/swift?r=")
        #expect(expand("https://x.test/{2}-{1}", "a b c") == "https://x.test/b-a")
    }

    @Test func argumentsArePercentEncodedForAQueryComponent() {
        #expect(expand("https://x.test/?q={query}", "a&b=c?d#e/f+g") == "https://x.test/?q=a%26b%3Dc%3Fd%23e%2Ff%2Bg")
        #expect(expand("https://x.test/?q={query}", "café ✓") == "https://x.test/?q=caf%C3%A9%20%E2%9C%93")
        #expect(expand("https://x.test/?q={query}", "a-b_c.d~e") == "https://x.test/?q=a-b_c.d~e")
    }

    @Test func schemesTheUserTypedAreAllowed() {
        #expect(expand("http://x.test/{query}", "a") == "http://x.test/a")
        #expect(expand("things:///add?title={query}", "milk") == "things:///add?title=milk")
        #expect(expand("x-devonthink://search?query={query}", "q") != nil)
    }

    @Test(arguments: ["file:///etc/{query}", "javascript:alert({query})", "data:text/html,{query}",
                      "FILE:///tmp", "JavaScript:void(0)", " file:///x"])
    func refusedSchemes(template: String) {
        guard case .failure(.refusedScheme) = QuicklinkTemplate.expand(template, arguments: "x") else {
            Issue.record("\(template) was not refused"); return
        }
        #expect(QuicklinkTemplate.validate(template: template) != nil)
    }

    @Test func aPlaceholderCannotSupplyTheScheme() {
        #expect(QuicklinkTemplate.expand("{query}", arguments: "javascript:alert(1)") == .failure(.noScheme))
        #expect(QuicklinkTemplate.expand("{1}://x", arguments: "file") == .failure(.noScheme))
        #expect(QuicklinkTemplate.validate(template: "example.com/{query}") == .noScheme)
        #expect(QuicklinkTemplate.validate(template: "https://example.com/{query}") == nil)
        // Arguments are encoded, so they cannot open a new scheme or break out of the component.
        #expect(expand("https://x.test/?q={query}", "javascript:alert(1)") == "https://x.test/?q=javascript%3Aalert%281%29")
    }

    @Test func examplesShipSwitchedOffAndValid() {
        #expect(Quicklink.examples.count == 4)
        #expect(Quicklink.examples.allSatisfy { !$0.enabled })
        #expect(Quicklink.examples.allSatisfy { QuicklinkTemplate.validate(template: $0.urlTemplate) == nil })
        #expect(Set(Quicklink.examples.map(\.keyword)).count == 4)
        #expect(SettingKey<[Quicklink]>.launcherQuicklinks.defaultValue == Quicklink.examples)
    }

    @Test func codableRoundTrip() throws {
        let link = Quicklink(name: "Docs", keyword: "doc", urlTemplate: "https://d.test/?q={query}", appBundleID: "com.apple.Safari")
        let data = try JSONEncoder().encode([link])
        #expect(try JSONDecoder().decode([Quicklink].self, from: data) == [link])
    }

    @Test func matcher() {
        let links = [Quicklink(name: "Code", keyword: "gh", urlTemplate: "https://g.test/?q={query}"),
                     Quicklink(name: "Off", keyword: "off", urlTemplate: "https://o.test/{query}", enabled: false)]
        #expect(QuicklinkMatcher.match("gh swift testing", links: links)?.arguments == "swift testing")
        #expect(QuicklinkMatcher.match("GH x", links: links)?.link.keyword == "gh")
        #expect(QuicklinkMatcher.match("gh", links: links)?.arguments == "")
        #expect(QuicklinkMatcher.match("ghost town", links: links) == nil)
        #expect(QuicklinkMatcher.match("off x", links: links) == nil)
        #expect(QuicklinkMatcher.match("", links: links) == nil)
    }
}

struct QuicklinkSettingsRulesTests {
    @Test func aHalfTypedQuicklinkIsNeverSavedOverAGoodOne() {
        let good = Quicklink(name: "Maps", keyword: "map", urlTemplate: "https://maps.apple.com/?q={query}")
        var typing = good
        typing.urlTemplate = "maps"                         // no scheme yet
        var fresh = Quicklink(name: "New", keyword: "n", urlTemplate: "nope")
        fresh.enabled = true
        #expect(QuicklinkSettingsRules.problem(typing) != nil)
        // The invalid edit keeps the last saved version; a never-saved invalid one is left out.
        #expect(QuicklinkSettingsRules.savable([typing, fresh], saved: [good]) == [good])
        typing.urlTemplate = "https://maps.apple.com/?q={query}x"
        #expect(QuicklinkSettingsRules.savable([typing], saved: [good]) == [typing])
    }

    @Test func deletingAnEmptyNeverSavedQuicklinkDoesNotAsk() {
        let blank = Quicklink(name: "New quicklink", keyword: "", urlTemplate: "https://", enabled: false)
        #expect(!QuicklinkSettingsRules.needsConfirmation(blank, saved: []))
        #expect(QuicklinkSettingsRules.needsConfirmation(blank, saved: [blank]))       // saved: ask
        var filled = blank
        filled.keyword = "gh"
        #expect(QuicklinkSettingsRules.needsConfirmation(filled, saved: []))
    }
}

@MainActor struct QuicklinksProviderTests {
    private func rig(_ links: [Quicklink]) -> (QuicklinksProvider, FakeWorkspace) {
        let settings = FakeSettings()
        settings.set(.launcherQuicklinks, links)
        let workspace = FakeWorkspace()
        return (QuicklinksProvider(settings: settings, workspace: workspace), workspace)
    }

    @Test func returnOpensTheExpandedURLAndNothingBefore() async throws {
        let (provider, workspace) = rig([Quicklink(name: "Code search", keyword: "gh",
                                                   urlTemplate: "https://github.com/search?q={query}",
                                                   appBundleID: "com.apple.Safari")])
        let row = try #require(await collect(provider, "gh swift testing").first?.first)
        #expect(row.title == "Code search: swift testing")
        #expect(row.subtitle == "https://github.com/search?q=swift%20testing")
        #expect(workspace.opened.isEmpty)   // typing makes no request
        let outcome = await row.action(command("gh swift testing"))
        #expect(isDismiss(outcome))
        #expect(workspace.opened.map(\.url.absoluteString) == ["https://github.com/search?q=swift%20testing"])
        #expect(workspace.opened.first?.bundleID == "com.apple.Safari")
    }

    @Test func aFailedOpenSaysSoAndKeepsTheBarOpen() async throws {
        let settings = FakeSettings()
        settings.set(.launcherQuicklinks, [Quicklink(name: "Maps", keyword: "map", urlTemplate: "https://maps.apple.com/?q={query}")])
        let workspace = FakeWorkspace()
        workspace.succeeds = false
        let notices = RecordingNoticePresenter()
        let provider = QuicklinksProvider(settings: settings, workspace: workspace, notices: notices)
        let row = try #require(await collect(provider, "map paris").first?.first)
        if case .keepOpen = await row.action(command("map paris")) {} else { Issue.record("expected keepOpen") }
        #expect(notices.shown.map(\.title) == ["Could not open Maps"])
    }

    @Test func aRefusedTemplateShowsWhyAndOpensNothing() async throws {
        let (provider, workspace) = rig([Quicklink(name: "Bad", keyword: "bad", urlTemplate: "javascript:alert('{query}')")])
        let row = try #require(await collect(provider, "bad x").first?.first)
        #expect(row.subtitle == "Refused: javascript: links are not allowed")
        if case .keepOpen = await row.action(command("bad x")) {} else { Issue.record("expected keepOpen") }
        #expect(workspace.opened.isEmpty)
    }

    @Test func typingTheNameOffersTheKeyword() async throws {
        let (provider, _) = rig([Quicklink(name: "Maps", keyword: "map", urlTemplate: "https://maps.apple.com/?q={query}")])
        let row = try #require(await collect(provider, "maps").first?.first)
        guard case .replaceQuery(let text) = await row.action(command("maps")) else { Issue.record("expected replaceQuery"); return }
        #expect(text == "map ")
    }

    @Test func disabledExamplesProduceNothing() async {
        let provider = QuicklinksProvider(settings: FakeSettings(), workspace: FakeWorkspace())
        #expect(await collect(provider, "gh swift").isEmpty)
        #expect(await collect(provider, "web cats").isEmpty)
    }

    @Test func staysOutOfReservedQueries() async {
        let (provider, _) = rig([Quicklink(name: "Colon", keyword: ":x", urlTemplate: "https://c.test/{query}")])
        #expect(await collect(provider, ":x y").isEmpty)
        #expect(await collect(provider, "= 1").isEmpty)
    }

    @Test func verbOpens() async {
        let (provider, workspace) = rig([Quicklink(name: "Code", keyword: "gh", urlTemplate: "https://g.test/?q={query}")])
        #expect(await provider.open(keyword: "GH", arguments: "a b") == .done("Opened Code."))
        #expect(workspace.opened.first?.url.absoluteString == "https://g.test/?q=a%20b")
        if case .failed = await provider.open(keyword: "nope", arguments: nil) {} else { Issue.record("expected failure") }
        workspace.succeeds = false
        if case .failed = await provider.open(keyword: "gh", arguments: nil) {} else { Issue.record("expected failure") }
    }
}
