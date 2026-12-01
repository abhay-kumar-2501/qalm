import AvionicsCore
import SwiftUI

/// Settings pane: rename, edit and delete saved live queries.
struct LauncherSettingsView: View {
    let store: LiveQueryStore
    let windows: LiveQueryWindows

    var body: some View {
        Form {
            Section("Live queries") {
                if store.queries.isEmpty {
                    Text("None yet. Type ? and a filter in the command bar (for example ? kind:pdf modified:7d), then choose Save as Live Query.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.queries) { query in
                    LiveQueryRow(query: query, store: store, windows: windows)
                }
                if let error = store.lastError {
                    Text(error).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct LiveQueryRow: View {
    let query: LiveQuery
    let store: LiveQueryStore
    let windows: LiveQueryWindows

    @State private var name: String
    @State private var predicate: String
    @State private var scopes: String
    @State private var expanded = false

    init(query: LiveQuery, store: LiveQueryStore, windows: LiveQueryWindows) {
        self.query = query
        self.store = store
        self.windows = windows
        _name = State(initialValue: query.name)
        _predicate = State(initialValue: query.predicate)
        _scopes = State(initialValue: query.scopes.map(\.path).joined(separator: ", "))
    }

    private var predicateIsValid: Bool { FileSearch.metadataPredicate(from: predicate) != nil }
    private var parsedScopes: [URL] {
        scopes.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
    }
    private var canSave: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && predicateIsValid }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            TextField("Predicate", text: $predicate, axis: .vertical)
                .font(.system(.body, design: .monospaced))
            if !predicateIsValid {
                Text("Not a valid Spotlight predicate.").font(.caption).foregroundStyle(.red)
            }
            TextField("Folders (comma separated, empty = home)", text: $scopes)
            HStack {
                Button("Save") { commit() }.disabled(!canSave)
                Button("Delete", role: .destructive) {
                    windows.close(query.id)
                    store.delete(id: query.id)
                }
            }
        } label: {
            TextField("Name", text: $name)
                .textFieldStyle(.plain)
                .onSubmit { if canSave { commit() } }
        }
    }

    private func commit() {
        var updated = query
        updated.name = name.trimmingCharacters(in: .whitespaces)
        updated.predicate = predicate
        updated.scopes = parsedScopes
        if updated != query { windows.close(query.id) }
        store.update(updated)
    }
}
