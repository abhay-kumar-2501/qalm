import Foundation
import QalmCore

/// One copied calculator or unit result (v2 10.17).
struct CalcHistoryEntry: Codable, Equatable, Sendable {
    var expression: String
    var result: String
    /// The numeric value, for `ans`. nil for results that are not a plain number.
    var value: Double?
    var date: Date
}

/// History rules. Pure.
enum CalcHistory {
    static let cap = 50

    /// Newest first; an identical expression and result moves to the front instead of repeating.
    static func recording(_ entry: CalcHistoryEntry, in list: [CalcHistoryEntry], cap: Int = cap) -> [CalcHistoryEntry] {
        let rest = list.filter { !($0.expression == entry.expression && $0.result == entry.result) }
        return Array(([entry] + rest).prefix(cap))
    }

    /// The value `ans` stands for: the newest entry that has one.
    static func lastValue(in list: [CalcHistoryEntry]) -> Double? {
        list.lazy.compactMap(\.value).first
    }

    /// "=" alone (spaces allowed) asks for the history list.
    static func isHistoryQuery(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespaces) == "="
    }
}

/// `launcher.calcHistory` in the settings file.
@MainActor final class CalcHistoryStore {
    private let settings: any SettingsStoring
    private let now: () -> Date

    init(settings: any SettingsStoring, now: @escaping () -> Date = Date.init) {
        self.settings = settings
        self.now = now
    }

    var entries: [CalcHistoryEntry] { settings.get(.launcherCalcHistory) }
    var lastValue: Double? { CalcHistory.lastValue(in: entries) }

    func record(expression: String, result: String, value: Double?) {
        let entry = CalcHistoryEntry(expression: expression, result: result, value: value, date: now())
        settings.set(.launcherCalcHistory, CalcHistory.recording(entry, in: entries))
    }

    func clear() {
        settings.set(.launcherCalcHistory, [])
    }
}
