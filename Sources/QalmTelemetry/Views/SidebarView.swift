import QalmCore
import SwiftUI

/// The 184 pt page sidebar (spec 3.2): one 34 pt row per page with its symbol, sentence-case
/// title, and, where a free metric exists, a glance value and a two-minute sparkline (or the state
/// symbol at caution or warning). Pages with nothing to show are dimmed.
struct SidebarView: View {
    var model: TelemetryModel

    var body: some View {
        ScrollView {
            VStack(spacing: 1) {
                ForEach(TelemetryPage.all) { page in
                    row(page)
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 6)
        }
        .frame(width: TelemetryColumns.sidebarWidth)
        .scrollIndicators(.hidden)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pages")
    }

    private func row(_ page: TelemetryPage) -> some View {
        let selected = model.page == page
        let hasData = model.hasData(page)
        let metric = TelemetryLayout.glanceIDs[page].flatMap { model.sampler.model(for: $0) }
        let glance = metric.flatMap {
            SidebarGlance.make(descriptor: $0.descriptor, reading: $0.reading, samples: $0.samples, now: Date())
        }
        let title = KitText.sentenceCase(page.title)
        return Button { model.select(page: page) } label: {
            HStack(spacing: 8) {
                Image(systemName: RailView.systemImage(page))
                    .font(.body)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .frame(width: 18)
                Text(title).font(.callout).lineLimit(1).foregroundStyle(.primary)
                    .layoutPriority(1)
                Spacer(minLength: 2)
                if let glance {
                    // The title wins: the value drops out first, then the trend.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            Text(glance.text).font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                            trend(glance, title: title)
                        }
                        trend(glance, title: title)
                        EmptyView()
                    }
                }
            }
            .frame(height: 22)
            .opacity(hasData ? 1 : 0.4)
            .nativeRow(selected: selected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(glance.flatMap { g in metric.map { g.spoken($0.descriptor) } } ?? (hasData ? "" : "No metrics available"))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// The two-minute sparkline, or the state symbol at caution or warning.
    @ViewBuilder private func trend(_ glance: SidebarGlance, title: String) -> some View {
        if glance.state != .normal {
            Image(systemName: glance.state.symbolName).font(.caption).foregroundStyle(glance.state.color)
                .frame(width: 28, height: 12)
        } else {
            Sparkline(samples: glance.samples, window: SidebarGlance.trendWindow, showsArea: false,
                      showsEndDot: false, lineWidth: 1, label: "\(title) trend")
                .frame(width: 28, height: 12)
        }
    }
}
