import AppKit
import QalmCore
import SwiftUI

/// Copied files or a path (design spec 6.2): a `ThumbnailLoader` preview of the first file,
/// then every name with its size; a file that is gone is struck through with "No longer at
/// this path".
struct FilesPreview: View {
    let files: [ClipboardFileEntry]
    @State private var thumbnail: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
                } else if let first = files.first {
                    Image(nsImage: IconCache.shared.icon(forFile: first.url)).resizable().aspectRatio(contentMode: .fit)
                        .frame(width: 96, height: 96)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: 200)
            .accessibilityHidden(true)
            PreviewScroll {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(files) { file in
                        row(file)
                    }
                }
            }
        }
        .task(id: files.first?.url) {
            guard let first = files.first, first.exists else { return }
            thumbnail = await ThumbnailLoader.shared.thumbnail(for: first.url, size: 512)
        }
    }

    private func row(_ file: ClipboardFileEntry) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: IconCache.shared.icon(forFile: file.url)).resizable().frame(width: 18, height: 18)
                .opacity(file.exists ? 1 : 0.4)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(file.url.lastPathComponent)
                    .strikethrough(!file.exists)
                    .foregroundStyle(file.exists ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !file.exists {
                    Text("No longer at this path").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 6)
            if let size = file.size {
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    .font(NativeType.meta)
                    .foregroundStyle(.tertiary)
            } else if file.isDirectory {
                Text("Folder").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .frame(minHeight: 26)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(file.url.lastPathComponent)
        .accessibilityValue(file.exists ? (file.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "")
                                        : "No longer at this path")
    }
}
