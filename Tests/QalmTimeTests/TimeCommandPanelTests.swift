import Foundation
import QalmCore
import Testing
@testable import QalmTime

/// `clock` / `plan` and the "Open in Plan & time" secondary actions.
@MainActor @Suite struct TimeCommandPanelTests {
    private final class Opened {
        var tabs: [TimePanelTab?] = []
    }

    private func provider(_ h: TimeHarness, _ opened: Opened) -> TimeCommandProvider {
        TimeCommandProvider(controller: h.controller, openPanel: { opened.tabs.append($0) })
    }

    private func context(_ text: String) -> CommandContext {
        CommandContext(query: CommandQuery(text: text, sequence: 1), host: FakeCommandBar(), targetApp: nil)
    }

    @Test func clockAndPlanOpenThePanelOnTheLastTab() async throws {
        let h = TimeHarness()
        let opened = Opened()
        let p = provider(h, opened)
        for word in ["clock", "plan", "Clock"] {
            let items = p.items(for: word)
            #expect(items.count == 1)
            let item = try #require(items.first)
            #expect(item.title == "Plan & time")
            #expect(item.score == 0.95)
            let outcome = await item.action(context(word))
            guard case .dismiss = outcome else { Issue.record("expected dismiss"); return }
        }
        #expect(opened.tabs.count == 3)
        #expect(opened.tabs.allSatisfy { $0 == nil })
        #expect(p.items(for: "clock now").isEmpty)
    }

    @Test func partialKeywordsHintThePanel() {
        let h = TimeHarness()
        let p = provider(h, Opened())
        #expect(p.items(for: "clo").map(\.title) == ["Plan & time"])
        #expect(p.items(for: "pla").map(\.title) == ["Plan & time"])
    }

    @Test func existingRowsOfferOpenInPlanAndTime() async throws {
        let h = TimeHarness()
        let opened = Opened()
        let p = provider(h, opened)
        func openAction(_ item: CommandItem) -> CommandAction? {
            item.secondary.first { $0.title == TimeCommandProvider.openInPanelTitle }?.action
        }
        _ = await openAction(try #require(p.items(for: "timer").first))?(context("timer"))
        _ = await openAction(try #require(p.items(for: "timer 5m").first))?(context("timer 5m"))
        _ = await openAction(try #require(p.items(for: "stopwatch").first))?(context("stopwatch"))
        _ = await openAction(try #require(p.items(for: "pomodoro").first))?(context("pomodoro"))
        _ = await openAction(try #require(await p.itemsAsync(for: "schedule").first))?(context("schedule"))
        #expect(opened.tabs == [.timers, .timers, .stopwatch, .focus, .schedule])
        h.controller.startStopwatch()
        h.controller.startPomodoro()
        _ = h.controller.startTimer(name: "tea", seconds: 60)
        #expect(p.items(for: "timers").allSatisfy { openAction($0) != nil })
        #expect(openAction(try #require(p.items(for: "stopwatch").first)) != nil)
        #expect(openAction(try #require(p.items(for: "pomodoro").first)) != nil)
    }

    @Test func featureProviderOpensTheRealPanel() async throws {
        let h = TimeHarness()
        let p = try #require(h.feature.commandProviders.first as? TimeCommandProvider)
        let item = try #require(p.items(for: "stopwatch").first)
        let open = try #require(item.secondary.first { $0.title == TimeCommandProvider.openInPanelTitle })
        _ = await open.action(context("stopwatch"))
        #expect(h.feature.panel.isVisible == true)
        #expect(h.feature.panel.model?.tab == .stopwatch)
        h.feature.panel.close()
    }
}
