import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmLauncher

struct CalcHistoryRuleTests {
    private func entry(_ expression: String, _ result: String, _ value: Double? = nil, at seconds: Double = 0) -> CalcHistoryEntry {
        CalcHistoryEntry(expression: expression, result: result, value: value, date: Date(timeIntervalSince1970: seconds))
    }

    @Test func newestFirstCappedAtFifty() {
        var list: [CalcHistoryEntry] = []
        for i in 0..<60 { list = CalcHistory.recording(entry("\(i)+0", "\(i)", Double(i)), in: list) }
        #expect(list.count == 50)
        #expect(list.first?.expression == "59+0")
        #expect(list.last?.expression == "10+0")
    }

    @Test func aRepeatMovesToTheFront() {
        var list = [entry("1+1", "2", 2), entry("2*3", "6", 6)]
        list = CalcHistory.recording(entry("2*3", "6", 6, at: 9), in: list)
        #expect(list.map(\.expression) == ["2*3", "1+1"])
        #expect(list.first?.date == Date(timeIntervalSince1970: 9))
    }

    @Test func lastValueSkipsEntriesWithoutOne() {
        #expect(CalcHistory.lastValue(in: []) == nil)
        #expect(CalcHistory.lastValue(in: [entry("x", "y"), entry("1+1", "2", 2)]) == 2)
    }

    @Test func historyQuery() {
        #expect(CalcHistory.isHistoryQuery("="))
        #expect(CalcHistory.isHistoryQuery(" = "))
        #expect(!CalcHistory.isHistoryQuery("=1+1"))
        #expect(!CalcHistory.isHistoryQuery(""))
    }

    @Test func codable() throws {
        let list = [entry("1+1", "2", 2, at: 5), entry("12 km in mi", "7.456 mi", 7.456)]
        let data = try JSONEncoder().encode(list)
        #expect(try JSONDecoder().decode([CalcHistoryEntry].self, from: data) == list)
    }
}

struct CalculatorAnsTests {
    @Test func ansIsTheSuppliedValue() throws {
        #expect(Calculator.evaluate("ans * 2", ans: 21) == 42)
        #expect(Calculator.evaluate("ANS + 1", ans: 1) == 2)
        #expect(Calculator.evaluate("sqrt(ans)", ans: 16) == 4)
    }

    @Test func withoutAValueAnsDoesNotParse() {
        #expect(Calculator.evaluate("ans * 2") == nil)
        #expect(Calculator.evaluate("ans * 2", ans: .infinity) == nil)
        #expect(Calculator.evaluate("answer * 2", ans: 1) == nil)
    }

    @Test func ansAloneIsNotACalculation() {
        #expect(Calculator.evaluate("ans", ans: 3) == nil)
        #expect(Calculator.parse("ans", ans: 3)?.value == 3)
    }
}

@MainActor struct CalcHistoryProviderTests {
    @MainActor private struct Rig {
        let settings = FakeSettings()
        let history: CalcHistoryStore
        let name = privatePasteboardName()
        let calculator: CalculatorProvider
        let units: UnitsProvider
        init() {
            history = CalcHistoryStore(settings: settings, now: { Date(timeIntervalSince1970: 100) })
            calculator = CalculatorProvider(pasteboardGuard: PasteboardGuard(), history: history, pasteboardName: name)
            units = UnitsProvider(pasteboardGuard: PasteboardGuard(), history: history, pasteboardName: name)
        }
        var pasteboard: NSPasteboard { NSPasteboard(name: name) }
    }

    @Test func recordedOnReturnNotWhileTyping() async throws {
        let rig = Rig()
        defer { rig.pasteboard.releaseGlobally() }
        for text in ["2", "2*", "2*3"] { _ = await collect(rig.calculator, text) }
        #expect(rig.history.entries.isEmpty)
        let row = try #require(await collect(rig.calculator, "2*3").first?.first)
        _ = await row.action(command("2*3"))
        #expect(rig.history.entries == [CalcHistoryEntry(expression: "2*3", result: "6", value: 6,
                                                         date: Date(timeIntervalSince1970: 100))])
        #expect(rig.pasteboard.string(forType: .string) == "6")
    }

    @Test func unitResultsAreRecordedToo() async throws {
        let rig = Rig()
        defer { rig.pasteboard.releaseGlobally() }
        let row = try #require(await collect(rig.units, "12 km in mi").first?.first)
        _ = await row.action(command("12 km in mi"))
        #expect(rig.history.entries.first?.result == "7.456 mi")
        #expect(rig.history.entries.first?.expression == "12 km in mi")
    }

    @Test func ansUsesTheLastResult() async throws {
        let rig = Rig()
        defer { rig.pasteboard.releaseGlobally() }
        #expect(await collect(rig.calculator, "ans * 2").isEmpty)   // no history yet
        rig.history.record(expression: "40+2", result: "42", value: 42)
        let row = try #require(await collect(rig.calculator, "ans / 2").first?.first)
        #expect(row.title == "21")
    }

    @Test func equalsAloneListsTheHistory() async throws {
        let rig = Rig()
        defer { rig.pasteboard.releaseGlobally() }
        let empty = try #require(await collect(rig.calculator, "=").first)
        #expect(empty.map(\.title) == ["No calculations yet"])
        rig.history.record(expression: "1+1", result: "2", value: 2)
        rig.history.record(expression: "3*3", result: "9", value: 9)
        let rows = try #require(await collect(rig.calculator, "=").first)
        #expect(rows.map(\.title) == ["9", "2"])
        #expect(rows[0].score > rows[1].score)
        _ = await rows[1].action(command("="))
        #expect(rig.pasteboard.string(forType: .string) == "2")
        #expect(rig.history.entries.count == 2)   // copying from the list does not add an entry
        guard case .replaceQuery(let text) = await rows[0].secondary[0].action(command("=")) else {
            Issue.record("expected replaceQuery"); return
        }
        #expect(text == "3*3")
    }

    @Test func equalsPrefixStillCalculates() async throws {
        let rig = Rig()
        let row = try #require(await collect(rig.calculator, "= 2^10").first?.first)
        #expect(row.title == "1024")
        #expect(await collect(rig.units, "=12 km in mi").isEmpty)
    }

    @Test func clear() {
        let rig = Rig()
        rig.history.record(expression: "1+1", result: "2", value: 2)
        rig.history.clear()
        #expect(rig.history.entries.isEmpty)
    }
}
