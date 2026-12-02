import AppKit
import ImageIO
import LinkPresentation
import QalmCore
import SwiftUI
import UniformTypeIdentifiers

/// A copied link (design spec 6.2): host in `.title3`, the path and query broken onto lines,
/// query items as a key–value grid, and the default browser. With link icons on (opt-in), the
/// page title and icon from `LPMetadataProvider`.
struct LinkPreview: View {
    let url: URL
    let info: LinkInfo?
    let linkIconsOn: Bool

    struct Parts: Equatable {
        var host: String
        var pathLines: [String]
        var query: [(String, String)]
        var fragment: String?

        static func == (a: Parts, b: Parts) -> Bool {
            a.host == b.host && a.pathLines == b.pathLines && a.fragment == b.fragment
                && a.query.map { $0.0 + "=" + $0.1 } == b.query.map { $0.0 + "=" + $0.1 }
        }
    }

    /// The URL broken into what the preview shows. Pure.
    static func parts(of url: URL) -> Parts {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if url.scheme?.lowercased() == "mailto" {
            return Parts(host: components?.path ?? url.absoluteString, pathLines: [],
                         query: (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, fragment: nil)
        }
        let host = (components?.host ?? url.host ?? url.absoluteString) + (components?.port.map { ":\($0)" } ?? "")
        let path = components?.path ?? ""
        let pathLines = path.split(separator: "/").map { "/" + $0 }
        let query = (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        return Parts(host: host, pathLines: pathLines, query: query, fragment: components?.fragment)
    }

    var body: some View {
        let parts = Self.parts(of: url)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if let icon = info?.icon {
                    Image(decorative: icon, scale: 1).resizable().frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    let registrable = ClipboardActions.registrableHost(parts.host)
                    TypeTile(.monogram(String(registrable.prefix(1)), seed: registrable), size: 28)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(parts.host).font(.title3.weight(.semibold)).lineLimit(1)
                    if let title = info?.title {
                        Text(title).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            PreviewScroll {
                VStack(alignment: .leading, spacing: 10) {
                    if !parts.pathLines.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(parts.pathLines.enumerated()), id: \.offset) { _, line in
                                Text(line).font(NativeType.code).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                    if !parts.query.isEmpty {
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                            ForEach(Array(parts.query.enumerated()), id: \.offset) { _, item in
                                GridRow {
                                    Text(item.0).foregroundStyle(.secondary)
                                    Text(item.1).lineLimit(1).truncationMode(.middle)
                                }
                            }
                        }
                        .font(NativeType.code)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.4)))
                    }
                    if let fragment = parts.fragment {
                        Text("#" + fragment).font(NativeType.code).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 0)
            browserLine
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Link to \(parts.host)")
    }

    private var browserLine: some View {
        let app = NSWorkspace.shared.urlForApplication(toOpen: url)
        return HStack(spacing: 6) {
            if let app {
                Image(nsImage: IconCache.shared.icon(forFile: app)).resizable().frame(width: 16, height: 16)
                    .accessibilityHidden(true)
                Text("Opens in \(app.deletingPathExtension().lastPathComponent)")
            } else {
                Text("No app opens this link")
            }
            Spacer()
            if !linkIconsOn {
                Text("Page details off").foregroundStyle(.tertiary)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

/// `LPMetadataProvider` behind the opt-in `clipboard.linkIcons`. Called only by the panel
/// model after a link row has been selected for 400 ms; the result lives in that panel
/// session's memory.
@MainActor enum LinkMetadataFetcher {
    /// Providers in flight, kept alive until they answer.
    private static var inFlight: [UUID: LPMetadataProvider] = [:]

    static func fetch(_ url: URL) async -> LinkInfo? {
        let token = UUID()
        let provider = LPMetadataProvider()
        provider.timeout = 10
        inFlight[token] = provider
        defer { inFlight[token] = nil }
        let result: (String?, Data?)? = await withCheckedContinuation { continuation in
            provider.startFetchingMetadata(for: url) { metadata, _ in
                guard let metadata else {
                    continuation.resume(returning: nil)
                    return
                }
                let title = metadata.title
                guard let itemProvider = metadata.iconProvider ?? metadata.imageProvider else {
                    continuation.resume(returning: (title, nil))
                    return
                }
                itemProvider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    continuation.resume(returning: (title, data))
                }
            }
        }
        guard let result else { return nil }
        var icon: CGImage?
        if let data = result.1, let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceThumbnailMaxPixelSize: 64]
            icon = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        return LinkInfo(title: result.0, icon: icon)
    }
}
