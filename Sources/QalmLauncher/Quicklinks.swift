import AppKit
import QalmCore

/// A keyword that opens a URL built from what is typed after it (v2 10.14).
struct Quicklink: Codable, Equatable, Sendable, Identifiable {
    var id: UUID
    var name: String
    var keyword: String
    /// `{query}` is the whole argument text, `{1}`, `{2}`, … single words.
    var urlTemplate: String
    var appBundleID: String?
    var enabled: Bool

    init(id: UUID = UUID(), name: String, keyword: String, urlTemplate: String,
         appBundleID: String? = nil, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.keyword = keyword
        self.urlTemplate = urlTemplate
        self.appBundleID = appBundleID
        self.enabled = enabled
    }

    /// Shipped switched off.
    static let examples: [Quicklink] = [
        Quicklink(id: UUID(uuidString: "6F1C2A10-0000-4000-8000-000000000001")!, name: "Web search", keyword: "web",
                  urlTemplate: "https://duckduckgo.com/?q={query}", enabled: false),
        Quicklink(id: UUID(uuidString: "6F1C2A10-0000-4000-8000-000000000002")!, name: "Maps", keyword: "map",
                  urlTemplate: "https://maps.apple.com/?q={query}", enabled: false),
        Quicklink(id: UUID(uuidString: "6F1C2A10-0000-4000-8000-000000000003")!, name: "Video search", keyword: "yt",
                  urlTemplate: "https://www.youtube.com/results?search_query={query}", enabled: false),
        Quicklink(id: UUID(uuidString: "6F1C2A10-0000-4000-8000-000000000004")!, name: "Code search", keyword: "gh",
                  urlTemplate: "https://github.com/search?type=code&q={query}", enabled: false),
    ]
}

enum QuicklinkError: Error, Equatable, Sendable {
    case noScheme
    case refusedScheme(String)
    case invalidURL

    var message: String {
        switch self {
        case .noScheme: "The template needs a scheme, such as https://"
        case .refusedScheme(let scheme): "\(scheme): links are not allowed"
        case .invalidURL: "The result is not a valid URL"
        }
    }
}

/// Template expansion and the scheme rule. Pure.
enum QuicklinkTemplate {
    /// Never opened, whatever the template says.
    static let refusedSchemes: Set<String> = ["file", "javascript", "data"]

    /// RFC 3986 unreserved characters; everything else in an argument is percent-encoded.
    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// The template's literal scheme, lowercased. A placeholder cannot supply the scheme.
    static func scheme(of text: String) -> String? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let candidate = text[..<colon]
        guard let first = candidate.first, first.isASCII, first.isLetter,
              candidate.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) else { return nil }
        return candidate.lowercased()
    }

    /// The template's own problem, or nil when it may be used.
    static func validate(template: String) -> QuicklinkError? {
        guard let scheme = scheme(of: template.trimmingCharacters(in: .whitespaces)) else { return .noScheme }
        if refusedSchemes.contains(scheme) { return .refusedScheme(scheme) }
        return nil
    }

    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    /// Replaces `{query}` and `{1}`…`{9}` with percent-encoded arguments (missing ones become
    /// empty), then checks the template and the result.
    static func expand(_ template: String, arguments: String) -> Result<URL, QuicklinkError> {
        let template = template.trimmingCharacters(in: .whitespaces)
        if let error = validate(template: template) { return .failure(error) }
        let whole = arguments.trimmingCharacters(in: .whitespaces)
        let words = whole.split(whereSeparator: \.isWhitespace).map(String.init)
        var text = template.replacingOccurrences(of: "{query}", with: encode(whole))
        for index in 1...9 {
            let value = index <= words.count ? encode(words[index - 1]) : ""
            text = text.replacingOccurrences(of: "{\(index)}", with: value)
        }
        guard let url = URL(string: text), let resultScheme = url.scheme?.lowercased() else { return .failure(.invalidURL) }
        if refusedSchemes.contains(resultScheme) { return .failure(.refusedScheme(resultScheme)) }
        guard resultScheme == scheme(of: template) else { return .failure(.invalidURL) }
        return .success(url)
    }
}

/// Opens URLs and apps. Tests inject a recorder; nothing is requested until Return.
@MainActor protocol WorkspaceOpening: AnyObject {
    func open(_ url: URL, withAppBundleID bundleID: String?) async -> Bool
    func openApplication(at url: URL) async -> Bool
}

@MainActor final class SystemWorkspace: WorkspaceOpening {
    init() {}

    func open(_ url: URL, withAppBundleID bundleID: String?) async -> Bool {
        let workspace = NSWorkspace.shared
        if let bundleID, let app = workspace.urlForApplication(withBundleIdentifier: bundleID) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            return (try? await workspace.open([url], withApplicationAt: app, configuration: configuration)) != nil
        }
        return workspace.open(url)
    }

    func openApplication(at url: URL) async -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        return (try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)) != nil
    }
}

/// Matching typed text against quicklinks.
enum QuicklinkMatcher {
    /// `gh swift testing` → the `gh` quicklink with "swift testing". Keyword match is
    /// case-insensitive and must be the whole first word. Disabled links never match.
    static func match(_ text: String, links: [Quicklink]) -> (link: Quicklink, arguments: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let keyword = trimmed.prefix { !$0.isWhitespace }
        guard !keyword.isEmpty else { return nil }
        guard let link = links.first(where: {
            $0.enabled && !$0.keyword.isEmpty && $0.keyword.caseInsensitiveCompare(String(keyword)) == .orderedSame
        }) else { return nil }
        return (link, trimmed.dropFirst(keyword.count).trimmingCharacters(in: .whitespaces))
    }
}

/// Quicklink rows.
@MainActor final class QuicklinksProvider: CommandProvider {
    let id = "launcher.quicklinks"
    let feature = FeatureID.launcher
    private let settings: any SettingsStoring
    private let workspace: any WorkspaceOpening
    private let notices: (any NoticePresenting)?

    init(settings: any SettingsStoring, workspace: any WorkspaceOpening, notices: (any NoticePresenting)? = nil) {
        self.settings = settings
        self.workspace = workspace
        self.notices = notices
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !isReservedPrefixQuery(text) else { return singleSnapshot([]) }
        let links = settings.get(.launcherQuicklinks)
        if let (link, arguments) = QuicklinkMatcher.match(text, links: links) {
            return singleSnapshot([item(link, arguments: arguments)])
        }
        // A name typed without the keyword: offer to fill the keyword in.
        var rows: [CommandItem] = []
        for link in links where link.enabled {
            guard let score = Ranking.commandScore(query: text, title: link.name) else { continue }
            rows.append(CommandItem(id: "\(id):\(link.id.uuidString)", title: link.name,
                                    subtitle: "Quicklink · type \(link.keyword) and your text",
                                    icon: .symbol("link"), score: score,
                                    action: { _ in .replaceQuery(link.keyword + " ") },
                                    preview: LauncherPreviews.quicklink(link, arguments: ""),
                                    completion: link.keyword + " "))
        }
        return singleSnapshot(rows)
    }

    private func item(_ link: Quicklink, arguments: String) -> CommandItem {
        let rowID = "\(id):\(link.id.uuidString)"
        switch QuicklinkTemplate.expand(link.urlTemplate, arguments: arguments) {
        case .failure(let error):
            return CommandItem(id: rowID, title: link.name, subtitle: "Refused: \(error.message)",
                               icon: .symbol("nosign"), score: 0.96,
                               action: { _ in NSSound.beep(); return .keepOpen },
                               accessory: .tag("Refused", .warning))
        case .success(let url):
            let workspace = workspace
            let notices = notices
            return CommandItem(id: rowID, title: arguments.isEmpty ? link.name : "\(link.name): \(arguments)",
                               subtitle: url.absoluteString, icon: .symbol("link"), score: 0.96,
                               action: { _ in
                                   if await workspace.open(url, withAppBundleID: link.appBundleID) { return .dismiss }
                                   // Say what went wrong and keep the bar open, so the text is not lost.
                                   notices?.show(Notice(id: "launcher.quicklink.failed", title: "Could not open \(link.name)",
                                                        message: "Check the link in Settings, then try again."))
                                   return .keepOpen
                               },
                               preview: LauncherPreviews.quicklink(link, arguments: arguments))
        }
    }

    /// The `launcher.openQuicklink` verb's body.
    func open(keyword: String, arguments: String?) async -> VerbOutcome {
        let links = settings.get(.launcherQuicklinks)
        guard let link = links.first(where: { $0.enabled && $0.keyword.caseInsensitiveCompare(keyword) == .orderedSame }) else {
            return .failed("No enabled quicklink with keyword \"\(keyword)\".")
        }
        switch QuicklinkTemplate.expand(link.urlTemplate, arguments: arguments ?? "") {
        case .failure(let error): return .failed(error.message)
        case .success(let url):
            return await workspace.open(url, withAppBundleID: link.appBundleID)
                ? .done("Opened \(link.name).") : .failed("Could not open \(url.absoluteString).")
        }
    }
}
