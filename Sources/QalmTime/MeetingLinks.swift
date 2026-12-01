import Foundation

/// Finds a video-call link in an event's URL, location or notes. Pure.
///
/// Known services: Zoom, Google Meet, Microsoft Teams, Webex, FaceTime. A link to anything else
/// is ignored, so Return on an event never opens an arbitrary page.
enum MeetingLinks {
    /// The first meeting link, looking at the event URL, then the location, then the notes.
    static func link(url: URL?, location: String?, notes: String?) -> URL? {
        if let url, isMeetingURL(url) { return url }
        for text in [location, notes] {
            guard let text else { continue }
            if let found = urls(in: text).first(where: isMeetingURL) { return found }
        }
        return nil
    }

    /// Every http(s), zoommtg or facetime URL in `text`, in order.
    static func urls(in text: String) -> [URL] {
        guard let regex = try? NSRegularExpression(pattern: #"(?:https?|zoommtg|facetime|facetime-audio)://[^\s<>"'\)\]]+"#,
                                                   options: [.caseInsensitive]) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let r = Range(match.range, in: text) else { return nil }
            var candidate = String(text[r])
            while let last = candidate.last, ".,;:!?".contains(last) { candidate.removeLast() }
            return URL(string: candidate)
        }
    }

    static func isMeetingURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        switch scheme {
        case "zoommtg", "zoomus", "facetime", "facetime-audio":
            return true
        case "http", "https":
            guard let host = url.host?.lowercased() else { return false }
            if matches(host, "zoom.us") || matches(host, "zoomgov.com") { return true }
            if host == "meet.google.com" { return url.path.count > 1 }
            if host == "teams.microsoft.com" || host == "teams.live.com" || host == "teams.microsoft.us" { return true }
            if matches(host, "webex.com") { return true }
            if host == "facetime.apple.com" { return true }
            return false
        default:
            return false
        }
    }

    /// `host` is `domain` or a subdomain of it (never `evilzoom.us`).
    private static func matches(_ host: String, _ domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    /// Which service a link belongs to, for the row subtitle.
    static func serviceName(_ url: URL) -> String? {
        guard isMeetingURL(url) else { return nil }
        let host = url.host?.lowercased() ?? ""
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme.hasPrefix("zoom") || host.contains("zoom") { return "Zoom" }
        if host == "meet.google.com" { return "Google Meet" }
        if host.contains("teams") { return "Teams" }
        if host.contains("webex") { return "Webex" }
        return "FaceTime"
    }
}
