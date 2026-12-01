import QalmCore
import SwiftUI

/// Settings > Capture: the snippets library, the recent colours and a note on text from screen.
struct CaptureSettingsView: View {
    let store: SnippetStore
    let settings: any SettingsStoring
    @State private var editing: Snippet?
    @State private var isNew = false
    @State private var recent: [String] = []
    @State private var ocrInstant = OCRSettings.instant.defaultValue
    @State private var ocrKeepLineBreaks = OCRSettings.keepLineBreaks.defaultValue

    var body: some View {
        Form {
            Section("Snippets") {
                if let error = store.loadError { Text(error).foregroundStyle(.orange).font(.caption) }
                if store.snippets.isEmpty {
                    Text("No snippets yet.").foregroundStyle(.secondary)
                }
                ForEach(store.snippets) { snippet in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(snippet.name)
                            Text(";\(snippet.keyword)  \(CaptureCommandProvider.preview(snippet.text))")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button("Edit") { isNew = false; editing = snippet }
                        Button("Delete", role: .destructive) { store.delete(snippet.id) }
                    }
                }
                Button("Add Snippet…") {
                    isNew = true
                    editing = Snippet(name: "", keyword: "", text: "")
                }
                Text("In the command bar type ; and a name or keyword. Return pastes into the app you were in; ⌘Return copies. Placeholders: {date}, {time}, {clipboard}, {uuid}. Snippets are never expanded as you type: that would need a keyboard monitor, which qalm does not install.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Colour picker") {
                if recent.isEmpty {
                    Text("Pick a colour from the command bar (type color).").foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(recent, id: \.self) { hex in
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(RGBColor(hex: hex).map { Color(red: $0.red, green: $0.green, blue: $0.blue) } ?? .clear)
                                    .frame(width: 16, height: 16)
                                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.secondary.opacity(0.5)))
                                Text(hex).font(.system(.caption, design: .monospaced))
                            }
                        }
                    }
                    Button("Clear recent colours") {
                        settings.set(RecentColors.key, [])
                        recent = []
                    }
                }
            }
            Section("Text from screen") {
                Toggle("Copy as soon as the selection ends", isOn: $ocrInstant)
                    .onChange(of: ocrInstant) { _, value in settings.set(OCRSettings.instant, value) }
                Toggle("Keep line breaks", isOn: $ocrKeepLineBreaks)
                    .onChange(of: ocrKeepLineBreaks) { _, value in settings.set(OCRSettings.keepLineBreaks, value) }
                Text("Type ocr in the command bar. Detected text lights up: click a line, drag over text or press A, then Return copies what the card shows. It needs Screen Recording. The frozen frame is held in memory only while you pick: never saved, never sent.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            recent = settings.get(RecentColors.key)
            ocrInstant = settings.get(OCRSettings.instant)
            ocrKeepLineBreaks = settings.get(OCRSettings.keepLineBreaks)
        }
        .sheet(item: $editing) { snippet in
            SnippetEditor(draft: snippet, isNew: isNew, store: store) { editing = nil }
        }
    }
}

struct SnippetEditor: View {
    @State var draft: Snippet
    let isNew: Bool
    let store: SnippetStore
    var done: () -> Void
    @State private var error: String?

    var body: some View {
        Form {
            TextField("Name", text: $draft.name)
            TextField("Keyword (after the ;)", text: $draft.keyword)
            Text("Text").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $draft.text)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 120)
            Text("Placeholders: {date} {time} {clipboard} {uuid}").font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        try store.save(draft)
                        done()
                    } catch let problem as SnippetValidationError {
                        error = problem.message
                    } catch {
                        self.error = "The snippet could not be saved: \(error.localizedDescription)"
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 420)
    }
}
