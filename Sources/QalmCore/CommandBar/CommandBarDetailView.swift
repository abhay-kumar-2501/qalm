import AppKit
import CoreServices
import SwiftUI
import UniformTypeIdentifiers

/// The detail pane (design spec 3.8): a preview of the selected row. Everything is read-only;
/// file and bundle reads run off the main actor inside `.task(id:)`, so a new selection cancels
/// the previous load. Until content arrives the pane shows a skeleton: the type icon at 64 pt,
/// 30 % opacity.
struct CommandBarDetailView: View {
    let item: CommandItem?
    /// The panel's memo of file reads (nil: no memo).
    var memo: CommandBarModel?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            if let item {
                content(item)
                    .id(item.id)
                    .transition(.opacity)
            }
        }
        .padding(CommandBarLayout.detailPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .animation(NativeMotion.resolved(NativeMotion.settle, reduceMotion: reduceMotion), value: item?.id)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview")
    }

    @ViewBuilder private func content(_ item: CommandItem) -> some View {
        switch item.preview {
        case .file(let url): CommandFilePreview(url: url, memo: memo)
        case .app(let url): CommandAppPreview(url: url)
        case .image(let url): CommandImagePreview(url: url, title: item.title)
        case .text(let text, let language): CommandTextPreview(text: text, language: language)
        case .color(let hex): CommandColorPreview(hex: hex)
        case .facts(let title, let symbol, let rows): CommandFactsPreview(title: title, symbol: symbol, rows: rows)
        case .miniScreen(let spec):
            VStack(alignment: .leading, spacing: 12) {
                MiniScreenView(spec: spec)
                    .frame(maxWidth: .infinity)
                caption(for: spec, item: item)
            }
        case .screens(let specs, let lines):
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: min(max(specs.count, 1), 2)),
                          spacing: 10) {
                    ForEach(Array(specs.enumerated()), id: \.offset) { MiniScreenView(spec: $0.element) }
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    Text(line)
                        .font(index == 0 ? .body : .callout)
                        .foregroundStyle(index == 0 ? .primary : .secondary)
                }
            }
        case .custom(let make): make()
        case .answer, .none: CommandPreviewSkeleton(icon: item.icon, title: item.title)
        }
    }

    private func caption(for spec: MiniScreenSpec, item: CommandItem) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.title3)
                if let ghost = spec.ghost {
                    Text("Window will fill " + MiniScreenSpec.placementWords(ghost))
                        .font(.callout).foregroundStyle(.secondary)
                } else if let subtitle = item.subtitle {
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if case .shortcut(let keys) = item.accessory { ShortcutText(keys).font(.title3) }
        }
    }
}

/// The loading state: the row's icon at 64 pt, 30 % opacity.
struct CommandPreviewSkeleton: View {
    let icon: CommandIcon
    var title: String?

    var body: some View {
        VStack(spacing: 12) {
            CommandIconView(icon: icon)
                .font(.system(size: 44))
                .frame(width: 64, height: 64)
                .opacity(0.3)
            if let title {
                Text(title).font(.title3).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title.map { "Loading preview of \($0)" } ?? "Loading preview")
    }
}

// MARK: - Facts grid

/// Label–value lines, labels trailing-aligned in secondary.
struct CommandFactsGrid: View {
    let rows: [CommandFact]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 5) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    Text(row.label)
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)
                    Text(row.value)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.callout)
    }
}

struct CommandFactsPreview: View {
    let title: String
    let symbol: String?
    let rows: [CommandFact]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .accessibilityHidden(true)
                }
                Text(title).font(.title3).lineLimit(2)
            }
            CommandFactsGrid(rows: rows)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - File

/// Metadata of a file, read off the main actor.
struct CommandFileFacts: Sendable, Equatable {
    var name: String
    var kind: String?
    var size: Int?
    var modified: Date?
    var created: Date?
    var location: String
    var tags: [String]
    var isDirectory: Bool
    var isText: Bool

    /// Reads `URLResourceValues`; never touches file contents.
    static func load(_ url: URL) async -> CommandFileFacts {
        await Task.detached(priority: .userInitiated) { read(url) }.value
    }

    static func read(_ url: URL) -> CommandFileFacts {
        let keys: Set<URLResourceKey> = [.localizedTypeDescriptionKey, .fileSizeKey, .contentModificationDateKey,
                                         .creationDateKey, .tagNamesKey, .isDirectoryKey, .contentTypeKey]
        let values = try? url.resourceValues(forKeys: keys)
        let type = values?.contentType
        return CommandFileFacts(
            name: url.lastPathComponent,
            kind: values?.localizedTypeDescription,
            size: values?.fileSize,
            modified: values?.contentModificationDate,
            created: values?.creationDate,
            location: abbreviatedPath(url.deletingLastPathComponent().path),
            tags: values?.tagNames ?? [],
            isDirectory: values?.isDirectory ?? false,
            isText: type.map(isTextType) ?? false)
    }

    /// Plain text, source code and structured text: previewed as text, not as a thumbnail.
    static func isTextType(_ type: UTType) -> Bool {
        [UTType.plainText, .sourceCode, .json, .xml, .yaml, .script, .commaSeparatedText].contains { type.conforms(to: $0) }
    }

    /// `~/Documents/Rides` for paths in the home folder.
    static func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// The label–value lines of the pane.
    var rows: [CommandFact] {
        var rows: [CommandFact] = []
        if let kind { rows.append(CommandFact("Kind", kind)) }
        if let size, !isDirectory { rows.append(CommandFact("Size", ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))) }
        if let modified { rows.append(CommandFact("Modified", modified.formatted(date: .abbreviated, time: .shortened))) }
        if let created { rows.append(CommandFact("Created", created.formatted(date: .abbreviated, time: .shortened))) }
        rows.append(CommandFact("Where", location))
        return rows
    }

    /// The first `limit` bytes as text (UTF-8, lossy), off the main actor.
    static func head(of url: URL, limit: Int = 64 * 1024) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: limit) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }.value
    }
}

struct CommandFilePreview: View {
    let url: URL
    var memo: CommandBarModel?

    @State private var loadedFacts: CommandFileFacts?
    @State private var thumbnail: NSImage?
    @State private var loadedText: String?

    private var facts: CommandFileFacts? { loadedFacts ?? memo?.fileFacts[url] }
    private var text: String? { loadedText ?? memo?.fileHeads[url] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            well
            if let facts {
                Text(facts.name).font(.title3).lineLimit(2).truncationMode(.middle)
                CommandFactsGrid(rows: facts.rows)
                if !facts.tags.isEmpty { tagDots(facts.tags) }
            } else {
                Text(url.lastPathComponent).font(.title3).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: url) {
            let loaded: CommandFileFacts
            if let known = memo?.fileFacts[url] {
                loaded = known
            } else {
                loaded = await CommandFileFacts.load(url)
                guard !Task.isCancelled else { return }
                loadedFacts = loaded
                memo?.remember(loaded, for: url)
            }
            if loaded.isText {
                guard memo?.fileHeads[url] == nil else { return }
                let head = await CommandFileFacts.head(of: url)
                guard !Task.isCancelled, let head else { return }
                loadedText = head
                memo?.remember(head: head, for: url)
            } else {
                let image = await ThumbnailLoader.shared.thumbnail(for: url, size: 512)
                guard !Task.isCancelled else { return }
                thumbnail = image
            }
        }
    }

    @ViewBuilder private var well: some View {
        let shape = RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous)
        ZStack {
            shape.fill(.quaternary.opacity(0.6))
            if let text {
                CommandCodeView(text: text, language: CommandTextPreview.language(forExtension: url.pathExtension), lineLimit: 24)
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(10)
                    .transition(.opacity)
            } else {
                Image(nsImage: IconCache.shared.icon(forFile: url))
                    .resizable()
                    .frame(width: 64, height: 64)
                    .opacity(0.3)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 96, maxHeight: 260)
        .clipShape(shape)
        .layoutPriority(-1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text != nil ? "Text preview" : "Thumbnail of \(url.lastPathComponent)")
    }

    private func tagDots(_ tags: [String]) -> some View {
        HStack(spacing: 6) {
            ForEach(tags, id: \.self) { tag in
                HStack(spacing: 4) {
                    Circle().fill(Self.tagColor(tag)).frame(width: 8, height: 8)
                    Text(tag).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tags: " + tags.joined(separator: ", "))
    }

    /// Finder's colour tags by name; other tags in grey.
    static func tagColor(_ tag: String) -> Color {
        switch tag.lowercased() {
        case "red": .red
        case "orange": .orange
        case "yellow": .yellow
        case "green": .green
        case "blue": .blue
        case "purple": .purple
        default: .gray
        }
    }
}

// MARK: - App

/// Facts about an application bundle, read off the main actor.
struct CommandAppFacts: Sendable, Equatable {
    var name: String
    var version: String?
    var bundleID: String?
    var lastUsed: Date?

    static func load(_ url: URL) async -> CommandAppFacts {
        await Task.detached(priority: .userInitiated) { read(url) }.value
    }

    static func read(_ url: URL) -> CommandAppFacts {
        let bundle = Bundle(url: url)
        let info = bundle?.infoDictionary ?? [:]
        let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
        var version = info["CFBundleShortVersionString"] as? String
        if let build = info["CFBundleVersion"] as? String, let short = version, build != short { version = "\(short) (\(build))" }
        var lastUsed: Date?
        if let item = MDItemCreateWithURL(nil, url as CFURL) {
            lastUsed = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
        }
        return CommandAppFacts(name: name, version: version, bundleID: bundle?.bundleIdentifier, lastUsed: lastUsed)
    }

    /// On-screen windows of `pid` (CG window list: bounds and owner only, no titles).
    static func windowCount(pid: pid_t) async -> Int {
        await Task.detached(priority: .userInitiated) { () -> Int in
            guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return 0 }
            return list.filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }.count
        }.value
    }

    /// "Running · 3 windows", "Running", "Not running".
    static func runningText(running: Bool, windows: Int) -> String {
        guard running else { return "Not running" }
        switch windows {
        case 0: return "Running"
        case 1: return "Running · 1 window"
        default: return "Running · \(windows) windows"
        }
    }
}

struct CommandAppPreview: View {
    let url: URL

    @State private var facts: CommandAppFacts?
    @State private var running: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: IconCache.shared.icon(forFile: url))
                    .resizable()
                    .frame(width: 96, height: 96)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(facts?.name ?? url.deletingPathExtension().lastPathComponent).font(.title3)
                    if let running { Text(running).font(.callout).foregroundStyle(.secondary) }
                }
            }
            if let facts {
                CommandFactsGrid(rows: rows(facts))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: url) {
            let loaded = await CommandAppFacts.load(url)
            guard !Task.isCancelled else { return }
            facts = loaded
            let app = loaded.bundleID.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
            var windows = 0
            if let app { windows = await CommandAppFacts.windowCount(pid: app.processIdentifier) }
            guard !Task.isCancelled else { return }
            running = CommandAppFacts.runningText(running: app != nil, windows: windows)
        }
    }

    private func rows(_ facts: CommandAppFacts) -> [CommandFact] {
        var rows: [CommandFact] = []
        if let version = facts.version { rows.append(CommandFact("Version", version)) }
        if let id = facts.bundleID { rows.append(CommandFact("Bundle ID", id)) }
        if let used = facts.lastUsed { rows.append(CommandFact("Last opened", used.formatted(date: .abbreviated, time: .shortened))) }
        rows.append(CommandFact("Where", CommandFileFacts.abbreviatedPath(url.deletingLastPathComponent().path)))
        return rows
    }
}

// MARK: - Image

struct CommandImagePreview: View {
    let url: URL
    let title: String
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous).fill(.quaternary.opacity(0.6))
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).padding(10)
                } else {
                    Image(nsImage: IconCache.shared.icon(forFile: url)).resizable().frame(width: 64, height: 64).opacity(0.3)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 120, maxHeight: 300)
            .accessibilityLabel("Image \(url.lastPathComponent)")
            Text(title).font(.title3).lineLimit(2)
        }
        .task(id: url) {
            let loaded = await ThumbnailLoader.shared.thumbnail(for: url, size: 512)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

// MARK: - Text

/// Monospaced text tinted with `CodeTint` (SwiftUI colours), first `lineLimit` lines.
struct CommandCodeView: View {
    let text: String
    let language: String?
    var lineLimit = 40

    var body: some View {
        // Code keeps its lines: long ones are clipped at the pane edge, not wrapped. The text
        // sits in an overlay so its natural width never widens the pane.
        Color.clear
            .overlay(alignment: .topLeading) {
                Text(Self.tinted(Self.head(text, lines: lineLimit), language: language))
                    .font(NativeType.code)
                    .lineSpacing(2)
                    .fixedSize()
                    .textSelection(.enabled)
            }
            .clipped()
            .accessibilityElement(children: .combine)
    }

    static func head(_ text: String, lines: Int) -> String {
        var count = 0
        var end = text.endIndex
        for index in text.indices where text[index] == "\n" {
            count += 1
            if count >= lines { end = index; break }
        }
        return String(text[..<end])
    }

    /// `CodeTint` tokens as SwiftUI foreground colours.
    static func tinted(_ code: String, language: String?) -> AttributedString {
        var attributed = AttributedString(code)
        for token in CodeTint.tokens(code, language: language) {
            guard let range = Range(token.range, in: code),
                  let target = Range(range, in: attributed) else { continue }
            attributed[target].foregroundColor = Color(nsColor: CodeTint.color(for: token.kind))
        }
        return attributed
    }
}

struct CommandTextPreview: View {
    let text: String
    let language: String?

    var body: some View {
        Group {
            if language == "" {
                Text(text)
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .textSelection(.enabled)
            } else {
                CommandCodeView(text: text, language: language)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(10)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous))
    }

    /// The `CodeTint` language for a file extension; nil lets `CodeTint` guess.
    static func language(forExtension ext: String) -> String? {
        switch ext.lowercased() {
        case "swift": "swift"
        case "js", "mjs", "cjs", "ts", "tsx", "jsx": "javascript"
        case "py": "python"
        case "go": "go"
        case "rs": "rust"
        case "c", "h", "m", "cc", "cpp", "hpp": "c"
        case "sh", "zsh", "bash", "command": "shell"
        case "sql": "sql"
        case "json": "json"
        case "html", "htm", "xml", "plist", "svg": "html"
        case "txt", "md", "markdown", "rtf", "csv": ""
        default: nil
        }
    }
}

// MARK: - Colour

struct CommandColorPreview: View {
    let hex: String

    var body: some View {
        let rgba = TypeTile.parseHex(hex)
        VStack(alignment: .leading, spacing: 14) {
            RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous)
                .fill(TypeTile.color(hex: hex) ?? .clear)
                .overlay(RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                .frame(width: 120, height: 120)
                .accessibilityLabel("Colour \(hex)")
            if let rgba {
                CommandFactsGrid(rows: Self.rows(r: rgba.r, g: rgba.g, b: rgba.b, hex: hex))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func rows(r: Double, g: Double, b: Double, hex: String) -> [CommandFact] {
        let color = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        color.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        func pct(_ x: CGFloat) -> Int { Int((x * 100).rounded()) }
        let white = contrastRatio(r: r, g: g, b: b, against: 1)
        let black = contrastRatio(r: r, g: g, b: b, against: 0)
        return [
            CommandFact("Hex", hex.uppercased()),
            CommandFact("RGB", "\(Int((r * 255).rounded())), \(Int((g * 255).rounded())), \(Int((b * 255).rounded()))"),
            CommandFact("HSB", "\(Int((h * 360).rounded()))°, \(pct(s))%, \(pct(v))%"),
            CommandFact("On white", String(format: "%.1f:1", white)),
            CommandFact("On black", String(format: "%.1f:1", black)),
        ]
    }

    /// WCAG contrast ratio of an sRGB colour against grey `level` (0 black, 1 white). Pure.
    static func contrastRatio(r: Double, g: Double, b: Double, against level: Double) -> Double {
        func linear(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let l1 = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        let l2 = linear(level)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}
