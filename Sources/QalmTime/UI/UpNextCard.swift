import QalmCore
import SwiftUI

/// The next (or current) event: calendar colour bar, title, time range, a relative line, the
/// detail and Join or Open Calendar.
struct UpNextCard: View {
    let model: TimePanelModel
    let event: CalendarEvent?
    let now: Date

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 2)
                .fill(EventColor.color(event?.colorHex))
                .frame(width: 4)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Up next")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                if let event {
                    content(event)
                } else {
                    Text("Nothing scheduled today or tomorrow.")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Open Calendar") { model.openCalendar() }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(width: 292, height: 196, alignment: .topLeading)
        .nativeCard()
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func content(_ event: CalendarEvent) -> some View {
        Text(event.title)
            .font(.title3)
            .lineLimit(2)
        Text(range(event))
            .font(.body.monospacedDigit())
            .foregroundStyle(.secondary)
        relative(event)
            .font(.callout.monospacedDigit())
            .foregroundStyle(Color.accentColor)
        let detail = ScheduleList.detail(event)
        if !detail.isEmpty {
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        Spacer(minLength: 0)
        if let link = event.meetingLink {
            Button("Join \(MeetingLinks.serviceName(link) ?? "meeting")") { model.open(event) }
                .buttonStyle(.borderedProminent)
        } else {
            Button("Open Calendar") { model.open(event) }
        }
    }

    private func range(_ event: CalendarEvent) -> String {
        if event.isAllDay { return ScheduleList.timeLabel(event, now: now, calendar: model.calendar) }
        let prefix = model.calendar.isDate(event.start, inSameDayAs: now) ? "" : "Tomorrow "
        return prefix + "\(ScheduleList.timeText(event.start, calendar: model.calendar))–\(ScheduleList.timeText(event.end, calendar: model.calendar))"
    }

    @ViewBuilder private func relative(_ event: CalendarEvent) -> some View {
        if event.isAllDay {
            Text("All day")
        } else if event.start > now {
            // System-driven countdown to the start; no app timer.
            HStack(spacing: 4) {
                Text("in")
                Text(timerInterval: now...event.start, countsDown: true)
            }
        } else {
            Text("Now, ends \(ScheduleList.timeText(event.end, calendar: model.calendar))")
        }
    }
}
