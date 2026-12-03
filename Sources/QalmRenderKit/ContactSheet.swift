import Foundation

/// Generates `<root>/index.html` (PRD 10.4): plain HTML, no scripts. First the before-and-after
/// pairs (the existing screenshot under `docs/screenshots/`, today's baseline render, then each
/// built-in theme side by side), then every surface with all its renders grouped by theme.
public enum ContactSheet {
    /// One before-and-after pair from PRD 10.4.
    public struct Pair: Sendable {
        public let number: Int
        /// Paths relative to `docs/screenshots/`.
        public let before: [String]
        public let id: SurfaceID
        public let states: [String]
    }

    public static let pairs: [Pair] = [
        Pair(number: 1, before: ["commandbar/commandbar-suggestions-dark.png", "commandbar/commandbar-suggestions.png"],
             id: .commandbar, states: ["suggestions"]),
        Pair(number: 2, before: ["commandbar/commandbar-answer-units.png"], id: .commandbar, states: ["answer"]),
        Pair(number: 3, before: ["commandbar/commandbar-sections-file-preview.png"], id: .commandbar, states: ["results-detail"]),
        Pair(number: 4, before: ["claude/chat-conversation.png", "claude/chat-conversation-dark.png"], id: .claude,
             states: ["conversation"]),
        Pair(number: 5, before: ["claude/chat-streaming.png"], id: .claude, states: ["streaming"]),
        Pair(number: 6, before: ["claude/selection-changes.png"], id: .selection, states: ["changes"]),
        Pair(number: 7, before: ["telemetry/telemetry-overview-dark.png", "telemetry/telemetry-overview-light.png"],
             id: .telemetry, states: ["overview"]),
        Pair(number: 8, before: ["island/island-idle-expanded.png", "island/island-volume-peek.png"], id: .island,
             states: ["idle-expanded", "volume-peek"]),
        Pair(number: 9, before: ["commandbar/clipboard-text.png", "commandbar/clipboard-image.png"], id: .clipboard,
             states: ["text", "image"]),
        Pair(number: 10, before: ["commandbar/control-panel.png", "commandbar/control-panel-failure.png"], id: .control,
             states: ["main", "failure"]),
        Pair(number: 11, before: [], id: .desktopLens, states: ["next-event", "default-day"]),
        Pair(number: 12, before: [], id: .menu, states: ["open"]),
    ]

    /// Writes `index.html` under `root` (the redesign folder, normally
    /// `docs/screenshots/redesign`) and returns its URL.
    @discardableResult
    public static func write(root: URL) throws -> URL {
        let html = render(root: root)
        let url = root.appendingPathComponent("index.html")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try html.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Every PNG under `root`, relative paths, sorted.
    static func pngs(under root: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        let base = root.standardizedFileURL.path + "/"
        var out: [String] = []
        for case let url as URL in walker where url.pathExtension == "png" {
            out.append(String(url.standardizedFileURL.path.dropFirst(base.count)))
        }
        return out.sorted()
    }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func figure(_ src: String, _ caption: String) -> String {
        "<figure><a href=\"\(esc(src))\"><img src=\"\(esc(src))\" loading=\"lazy\" alt=\"\(esc(caption))\"></a>"
            + "<figcaption>\(esc(caption))</figcaption></figure>"
    }

    static func render(root: URL) -> String {
        let all = pngs(under: root)
        let present = Set(all)
        let screenshots = root.deletingLastPathComponent()      // docs/screenshots
        var body = ""

        body += "<h2>Before and after</h2>\n"
        for pair in pairs {
            body += "<section class=\"pair\"><h3>\(pair.number). \(esc(pair.id.rawValue)) / \(esc(pair.states.joined(separator: ", ")))</h3>\n<div class=\"row\">"
            var cells = 0
            for before in pair.before where FileManager.default.fileExists(atPath: screenshots.appendingPathComponent(before).path) {
                body += figure("../\(before)", "before: \(before)"); cells += 1
            }
            for theme in ["baseline"] + RenderMatrix.builtInThemes {
                for state in pair.states {
                    for variant in [Variant.dark, .light] {
                        let path = RenderMatrix.path(theme: theme, id: pair.id, state: state, variant: variant)
                        if present.contains(path) { body += figure(path, "\(theme) \(state) \(variant.rawValue)"); cells += 1 }
                    }
                }
            }
            if cells == 0 { body += "<p class=\"none\">No renders yet.</p>" }
            body += "</div></section>\n"
        }

        body += "<h2>Surfaces</h2>\n"
        for id in SurfaceID.allCases {
            let files = all.filter { $0.split(separator: "/").dropFirst().first.map(String.init) == id.rawValue }
            body += "<section><h3>\(esc(id.rawValue)) <small>\(id.tag.rawValue), owner \(esc(id.owner))</small></h3>\n"
            if files.isEmpty {
                if case .none(let reason) = id.baseline {
                    body += "<p class=\"none\">No baseline: \(esc(reason)).</p>"
                } else {
                    body += "<p class=\"none\">No renders yet.</p>"
                }
            }
            let themes = ["baseline"] + RenderMatrix.builtInThemes
            let other = Set(files.compactMap { $0.split(separator: "/").first.map(String.init) }).subtracting(themes).sorted()
            for theme in themes + other {
                let group = files.filter { $0.hasPrefix(theme + "/") }
                guard !group.isEmpty else { continue }
                body += "<h4>\(esc(theme))</h4><div class=\"row\">"
                for file in group {
                    let name = String(file.split(separator: "/").last ?? "")
                    body += figure(file, String(name.dropFirst(id.rawValue.count + 1).dropLast(4)))
                }
                body += "</div>\n"
            }
            body += "</section>\n"
        }

        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>qalm redesign renders</title>
        <style>
        :root { color-scheme: light dark; --bg: #f4f4f6; --fg: #1d1d22; --muted: #6b6b75; --card: #ffffff; }
        @media (prefers-color-scheme: dark) { :root { --bg: #16161a; --fg: #ececf1; --muted: #9a9aa5; --card: #222228; } }
        body { margin: 0; padding: 24px 16px; background: var(--bg); color: var(--fg);
               font: 14px/1.45 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; }
        h1 { font-size: 22px; margin: 0 0 4px; } h2 { margin-top: 36px; font-size: 18px; }
        h3 { font-size: 15px; margin: 22px 0 8px; } h4 { font-size: 13px; color: var(--muted); margin: 10px 0 6px; }
        small, .none { color: var(--muted); font-weight: normal; }
        .row { display: flex; flex-wrap: wrap; gap: 12px; align-items: flex-start; }
        figure { margin: 0; background: var(--card); border-radius: 8px; padding: 8px; max-width: 100%; }
        img { display: block; max-width: min(420px, 100%); height: auto; border-radius: 4px; }
        figcaption { font-size: 12px; color: var(--muted); margin-top: 4px; word-break: break-all; }
        </style></head><body>
        <h1>qalm redesign renders</h1>
        <p class="none">Generated by scripts/render.sh. Before images are the existing files under docs/screenshots; baseline is today's UI rendered by the render kit; theme folders are the redesign.</p>
        \(body)
        </body></html>

        """
    }
}
