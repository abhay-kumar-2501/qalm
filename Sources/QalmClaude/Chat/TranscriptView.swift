import QalmCore
import SwiftUI

/// The transcript (spec 3.4): a lazy stack in a column at most 720 wide, anchored at the bottom.
/// It follows the stream only while the reader is within 40 pt of the bottom; otherwise a
/// "Jump to latest" capsule appears.
struct TranscriptView: View {
    let model: ChatModel
    var choose: (String) -> Void

    static let columnMaxWidth: CGFloat = 720
    static var followDistance: CGFloat { ChatPanelText.followDistance }

    @State private var position = ScrollPosition(edge: .bottom)
    @State private var nearBottom = true
    @State private var columnWidth: CGFloat = 448
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if model.entries.isEmpty {
            EmptyChatView(choose: choose)
        } else {
            ZStack(alignment: .bottom) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(model.entries) { entry in
                            EntryView(entry: entry, columnWidth: columnWidth, live: model.telemetryLive,
                                      streaming: model.isBusy && entry.id == model.entries.last?.id)
                                .id(entry.id)
                        }
                        if model.isBusy, model.entries.last?.role == .tool { ThinkingRow() }
                    }
                    .frame(maxWidth: Self.columnMaxWidth)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnWidth = $0 }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                }
                .scrollPosition($position)
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    ChatPanelText.isNearBottom(contentHeight: geometry.contentSize.height,
                                               offset: geometry.contentOffset.y,
                                               visibleHeight: geometry.containerSize.height)
                } action: { _, near in
                    nearBottom = near
                }
                .onChange(of: model.entries) {
                    if nearBottom { position.scrollTo(edge: .bottom) }
                }
                if !nearBottom {
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy) { position.scrollTo(edge: .bottom) }
                    } label: {
                        Label("Jump to latest", systemImage: "arrow.down")
                            .font(.callout)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor)))
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 10)
                    .transition(.opacity)
                }
            }
        }
    }
}
