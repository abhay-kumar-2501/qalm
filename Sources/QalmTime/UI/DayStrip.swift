import SwiftUI

/// Geometry of the day strip: a 24-hour track, one block per timed event, a now-line.
enum DayStripLayout {
    struct Block: Equatable, Identifiable {
        var id: String
        var x: CGFloat
        var width: CGFloat
        var colorHex: String?
    }

    static let minimumBlockWidth: CGFloat = 2

    /// Blocks for the timed events that touch `day`'s calendar day, clipped to it.
    static func blocks(_ events: [CalendarEvent], day: Date, calendar: Calendar, width: CGFloat) -> [Block] {
        let start = calendar.startOfDay(for: day)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start), width > 0 else { return [] }
        let span = end.timeIntervalSince(start)
        return events.compactMap { event in
            guard !event.isAllDay, event.end > start, event.start < end else { return nil }
            let from = max(event.start, start).timeIntervalSince(start) / span
            let to = min(event.end, end).timeIntervalSince(start) / span
            let x = CGFloat(from) * width
            let w = max(minimumBlockWidth, CGFloat(to - from) * width)
            return Block(id: event.id, x: min(x, width - w), width: w, colorHex: event.colorHex)
        }
    }

    /// The x of `now` on the strip of `now`'s day.
    static func nowX(_ now: Date, calendar: Calendar, width: CGFloat) -> CGFloat {
        let start = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return 0 }
        return CGFloat(now.timeIntervalSince(start) / end.timeIntervalSince(start)) * width
    }

    /// Hour ticks every 3 h (3, 6 … 21) as fractions of the width.
    static let tickHours = [3, 6, 9, 12, 15, 18, 21]
}

/// The day strip under the Up next card: a 24-hour capsule track, event blocks in their
/// calendar colours at 0.6 and a 2 pt accent now-line.
struct DayStrip: View {
    let events: [CalendarEvent]
    let now: Date
    let calendar: Calendar

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let trackHeight: CGFloat = 14
            ZStack(alignment: .topLeading) {
                Capsule()
                    .fill(.quaternary)
                    .frame(width: width, height: trackHeight)
                ForEach(DayStripLayout.blocks(events, day: now, calendar: calendar, width: width)) { block in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(EventColor.color(block.colorHex).opacity(0.6))
                        .frame(width: block.width, height: trackHeight)
                        .offset(x: block.x)
                }
                ForEach(DayStripLayout.tickHours, id: \.self) { hour in
                    let x = width * CGFloat(hour) / 24
                    Rectangle()
                        .fill(Color(nsColor: .separatorColor))
                        .frame(width: 1, height: 4)
                        .offset(x: x, y: trackHeight + 2)
                    if hour % 6 == 0 {
                        Text("\(hour)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .fixedSize()
                            .position(x: x, y: trackHeight + 14)
                    }
                }
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 2, height: trackHeight + 6)
                    .offset(x: DayStripLayout.nowX(now, calendar: calendar, width: width) - 1, y: -3)
            }
        }
        .frame(height: 36)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Today")
        .accessibilityValue(events.filter { !$0.isAllDay && calendar.isDate($0.start, inSameDayAs: now) }.count == 1
                            ? "1 event" : "\(events.filter { !$0.isAllDay && calendar.isDate($0.start, inSameDayAs: now) }.count) events")
    }
}

/// A calendar colour from `#RRGGBB`, gray when unknown.
enum EventColor {
    static func color(_ hex: String?) -> Color {
        guard let rgb = CalendarColor.rgb(hex) else { return .gray }
        return Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}
