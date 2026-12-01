import EventKit
import Foundation
import QalmCore

/// Undoes events, reminders and reminder lists Autopilot created (10A.6 scenarios 1 and 10:
/// "Undo removes it"). Only items whose identifiers the task journaled are touched.
struct EventKitUndoPerformer: UndoPerforming {
    func undo(_ entry: UndoEntry) async -> UndoResult {
        let store = EKEventStore()
        do {
            switch entry {
            case .createdEvent(let identifier):
                guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
                    return .failed("Calendar access is off, so the event could not be removed.")
                }
                guard let event = store.event(withIdentifier: identifier) else { return .undone("The event is already gone.") }
                let title = event.title ?? "event"
                try store.remove(event, span: .thisEvent, commit: true)
                return .undone("Removed \u{201C}\(title)\u{201D} from Calendar.")
            case .createdReminder(let identifier):
                guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
                    return .failed("Reminders access is off, so the reminder could not be removed.")
                }
                guard let reminder = store.calendarItem(withIdentifier: identifier) as? EKReminder else {
                    return .undone("The reminder is already gone.")
                }
                let title = reminder.title ?? "reminder"
                try store.remove(reminder, commit: true)
                return .undone("Removed the reminder \u{201C}\(title)\u{201D}.")
            case .createdReminderList(let identifier):
                guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
                    return .failed("Reminders access is off, so the list could not be removed.")
                }
                guard let list = store.calendar(withIdentifier: identifier) else { return .undone("The list is already gone.") }
                let title = list.title
                try store.removeCalendar(list, commit: true)
                return .undone("Removed the list \u{201C}\(title)\u{201D}.")
            default:
                return .manual(FileUndoPerformer.manualText(entry))
            }
        } catch {
            return .failed("Could not undo: \(error.localizedDescription)")
        }
    }
}
