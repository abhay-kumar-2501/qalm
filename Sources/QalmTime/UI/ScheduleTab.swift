import QalmCore
import SwiftUI

/// Schedule: read-only. The access states, then the Up next card and the day strip on the
/// left and today's and tomorrow's agenda on the right (design spec 2.7). The model holds the
/// calendar store observer only while this view is on screen.
struct ScheduleTab: View {
    @Bindable var model: TimePanelModel

    var body: some View {
        Group {
            switch model.scheduleAccess {
            case .notDetermined:
                ContentUnavailableView {
                    Label("See your day here", systemImage: "calendar")
                } description: {
                    Text("Read only. qalm never creates or changes events.")
                } actions: {
                    Button("Allow calendar access") { model.requestCalendarAccess() }
                        .buttonStyle(.borderedProminent)
                }
            case .denied:
                ContentUnavailableView {
                    Label("Calendar access is off", systemImage: "calendar")
                } description: {
                    Text("Read only. qalm never creates or changes events.")
                } actions: {
                    Button("Open Privacy settings") { model.openPrivacySettings() }
                }
            case .granted:
                // Refreshed each minute while visible (one update a minute).
                TimelineView(.everyMinute) { context in
                    granted
                        .onChange(of: context.date) { _, _ in model.refreshSchedule() }
                }
                .onKeyPress(.return) {
                    guard let event = model.upNext else { return .ignored }
                    model.open(event)
                    return .handled
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { model.setScheduleVisible(true) }
        .onDisappear { model.setScheduleVisible(false) }
    }

    private var granted: some View {
        let now = model.now()
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                UpNextCard(model: model, event: model.upNext, now: now)
                DayStrip(events: model.events, now: now, calendar: model.calendar)
                    .frame(width: 316)
                    .padding(.top, 4)
                Toggle("Show the next event on the Island", isOn: $model.calendarActivityOn)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.callout)
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .padding(.horizontal, 12)
            .frame(width: TimePanelView.instrumentWidth, alignment: .leading)
            Divider()
            agenda(now: now)
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder private func agenda(now: Date) -> some View {
        let sections = model.agenda
        if sections.isEmpty {
            Text("Nothing scheduled today or tomorrow.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(sections, id: \.title) { section in
                        Text(section.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, section.title == sections.first?.title ? 0 : 10)
                            .padding(.bottom, 2)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(section.events) { event in
                            AgendaRow(model: model, event: event, now: now)
                        }
                    }
                }
            }
        }
    }
}

/// One agenda row: colour dot, time, title, detail. The event in progress has an accent bar.
private struct AgendaRow: View {
    let model: TimePanelModel
    let event: CalendarEvent
    let now: Date

    var body: some View {
        let inProgress = !event.isAllDay && event.start <= now && event.end > now
        HStack(spacing: 10) {
            Capsule()
                .fill(inProgress ? Color.accentColor : Color.clear)
                .frame(width: 3, height: 28)
            Circle()
                .fill(EventColor.color(event.colorHex))
                .frame(width: 8, height: 8)
            Text(ScheduleList.timeLabel(event, now: now, calendar: model.calendar)
                .replacingOccurrences(of: "Tomorrow ", with: "")
                .replacingOccurrences(of: "Tomorrow, all day", with: "All day"))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title)
                    .lineLimit(1)
                let detail = ScheduleList.detail(event)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(height: 32)
        .nativeRow(selected: false)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.open(event) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.open(event) }
        .accessibilityHint(inProgress ? "In progress" : "")
    }
}
