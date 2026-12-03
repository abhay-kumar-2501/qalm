import AppKit
import QalmCore
import Observation
import SwiftUI

@MainActor @Observable final class LiveResultsModel {
    var hits: [FileHit] = []
    var isGathering = true
    let name: String

    init(name: String) { self.name = name }
}

/// Results windows for saved live queries. The underlying `NSMetadataQuery` (through
/// `FileSearching.live`) runs only while the window is open: closing the window cancels the
/// consuming task, which ends the stream and stops the query.
@MainActor final class LiveQueryWindows {
    private struct Entry {
        let panel: FloatingPanel
        let task: Task<Void, Never>
    }

    static let resultLimit = 200

    private let fileSearch: any FileSearching
    private var entries: [UUID: Entry] = [:]

    init(fileSearch: any FileSearching) { self.fileSearch = fileSearch }

    var openCount: Int { entries.count }

    func isOpen(_ id: UUID) -> Bool { entries[id] != nil }

    func open(_ query: LiveQuery) {
        if let existing = entries[query.id] {
            existing.panel.makeKeyAndOrderFront(nil)
            return
        }
        let model = LiveResultsModel(name: query.name)
        let stream = fileSearch.live(predicate: query.predicate, scopes: query.scopes, limit: Self.resultLimit)
        let task = Task { [weak model] in
            for await hits in stream {
                guard let model, !Task.isCancelled else { return }
                model.hits = hits
                model.isGathering = false
            }
            model?.isGathering = false
        }
        let panel = FloatingPanel(size: NSSize(width: 520, height: 420), resizable: true, titled: true,
                                  title: query.name)
        panel.closesOnResignKey = false
        panel.setContent(LiveResultsView(model: model))
        let id = query.id
        panel.onClose = { [weak self] in self?.windowClosed(id) }
        entries[id] = Entry(panel: panel, task: task)
        panel.show(.centeredOnMouseScreen)
    }

    /// Closes the window of one query (for example after it is deleted or edited).
    func close(_ id: UUID) {
        guard let entry = entries[id] else { return }
        entry.panel.close()
        windowClosed(id)   // also covers a panel that was already hidden
    }

    func closeAll() {
        for id in Array(entries.keys) { close(id) }
    }

    private func windowClosed(_ id: UUID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        entry.task.cancel()
        entry.panel.onClose = nil
        entry.panel.setContent(nil as EmptyView?)
    }
}

private struct LiveResultsView: View {
    let model: LiveResultsModel
    @State private var selection: Set<URL> = []

    var body: some View {
        VStack(spacing: 0) {
            if model.hits.isEmpty {
                Spacer()
                Text(model.isGathering ? "Searching…" : "No matching files")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                List(model.hits, id: \.url, selection: $selection) { hit in
                    HStack(spacing: 8) {
                        Image(nsImage: IconCache.shared.icon(forFile: hit.url))
                            .resizable().frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(hit.displayName).lineLimit(1)
                            Text((hit.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .contextMenu(forSelectionType: URL.self) { urls in
                    Button("Open") { urls.forEach { NSWorkspace.shared.open($0) } }
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
                } primaryAction: { urls in
                    urls.forEach { NSWorkspace.shared.open($0) }
                }
            }
            Divider()
            HStack {
                Text("\(model.hits.count) \(model.hits.count == 1 ? "file" : "files") · updates live")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
        }
        .frame(minWidth: 360, minHeight: 240)
    }
}
