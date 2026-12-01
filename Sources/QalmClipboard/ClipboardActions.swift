import Foundation
import QalmCore

/// The ⌘K entries for the selected item (design spec 6.2 "Extra actions", 6.3). Pure: the
/// panel model turns each `ID` into a closure.
enum ClipboardActions {
    enum ID: Hashable, Sendable {
        case paste, pastePlain, copy, togglePin, delete
        case copyColor(ColorFormat)
        case open, copyMarkdownLink, copyHost
        case compose, call, copyValue
        case copyMinified, copyPretty, pasteOneLine
        case reveal, copyPaths
        case edit
        case copyImageAsFile, saveImage, textFromImage, zoom
        case editExclusions, clearHistory
    }

    struct Descriptor: Equatable, Sendable {
        var id: ID
        var title: String
        var symbol: String
        var shortcut: [String] = []
        var role: CommandActionInfo.Role = .normal
    }

    /// Entries for `item` (nil when the list is empty), most specific first after Paste.
    static func descriptors(for item: ClipboardItem?, isJSON: Bool) -> [Descriptor] {
        var list: [Descriptor] = []
        if let item {
            let flavor = item.resolvedFlavor
            list.append(Descriptor(id: .paste, title: "Paste", symbol: "doc.on.clipboard", shortcut: ["↩"]))
            if item.kind == .text || item.kind == .richText {
                list.append(Descriptor(id: .pastePlain, title: "Paste as plain text", symbol: "textformat",
                                       shortcut: ["⇧", "↩"]))
            }
            list.append(Descriptor(id: .copy, title: "Copy", symbol: "doc.on.doc", shortcut: ["⌘", "↩"]))
            list += extras(for: flavor, item: item, isJSON: isJSON)
            list.append(Descriptor(id: .togglePin, title: item.isPinned ? "Unpin" : "Pin",
                                   symbol: item.isPinned ? "pin.slash" : "pin", shortcut: ["⌘", "P"]))
            list.append(Descriptor(id: .delete, title: "Delete", symbol: "trash", shortcut: ["⌘", "⌫"],
                                   role: .destructive))
        }
        list.append(Descriptor(id: .editExclusions, title: "Apps never recorded…", symbol: "hand.raised"))
        list.append(Descriptor(id: .clearHistory, title: "Clear history…", symbol: "trash.slash", role: .destructive))
        return list
    }

    static func extras(for flavor: ClipboardFlavor, item: ClipboardItem, isJSON: Bool) -> [Descriptor] {
        switch flavor {
        case .color:
            return ColorFormat.allCases.enumerated().map { index, format in
                Descriptor(id: .copyColor(format), title: "Copy as \(format.title)", symbol: "eyedropper",
                           shortcut: ["⌥", "⌘", "\(index + 1)"])
            }
        case .link:
            return [
                Descriptor(id: .open, title: "Open", symbol: "safari", shortcut: ["⌘", "O"]),
                Descriptor(id: .copyMarkdownLink, title: "Copy as Markdown link", symbol: "link"),
                Descriptor(id: .copyHost, title: "Copy host", symbol: "network"),
            ]
        case .email:
            return [Descriptor(id: .compose, title: "Compose", symbol: "envelope", shortcut: ["⌘", "O"]),
                    Descriptor(id: .copyValue, title: "Copy address", symbol: "doc.on.doc")]
        case .phone:
            return [Descriptor(id: .call, title: "Call", symbol: "phone", shortcut: ["⌘", "O"]),
                    Descriptor(id: .copyValue, title: "Copy number", symbol: "doc.on.doc")]
        case .code:
            var list: [Descriptor] = []
            if isJSON {
                list.append(Descriptor(id: .copyMinified, title: "Copy minified", symbol: "arrow.down.right.and.arrow.up.left"))
                list.append(Descriptor(id: .copyPretty, title: "Copy pretty", symbol: "text.alignleft"))
            }
            list.append(Descriptor(id: .pasteOneLine, title: "Paste as one line", symbol: "arrow.right.to.line"))
            list.append(Descriptor(id: .edit, title: "Edit before pasting", symbol: "pencil", shortcut: ["⌘", "E"]))
            return list
        case .path:
            return [Descriptor(id: .reveal, title: "Reveal in Finder", symbol: "folder", shortcut: ["⌘", "R"]),
                    Descriptor(id: .open, title: "Open", symbol: "arrow.up.forward.app", shortcut: ["⌘", "O"])]
        case .text, .number:
            return [Descriptor(id: .edit, title: "Edit before pasting", symbol: "pencil", shortcut: ["⌘", "E"])]
        case .richText:
            return [Descriptor(id: .edit, title: "Edit before pasting", symbol: "pencil", shortcut: ["⌘", "E"])]
        case .image:
            return [
                Descriptor(id: .zoom, title: "Zoom", symbol: "arrow.up.left.and.arrow.down.right", shortcut: ["⌘", "Y"]),
                Descriptor(id: .copyImageAsFile, title: "Copy as file", symbol: "doc.badge.plus"),
                Descriptor(id: .saveImage, title: "Save…", symbol: "square.and.arrow.down"),
                Descriptor(id: .textFromImage, title: "Text from image", symbol: "text.viewfinder"),
            ]
        case .files:
            return [Descriptor(id: .reveal, title: "Reveal in Finder", symbol: "folder", shortcut: ["⌘", "R"]),
                    Descriptor(id: .open, title: "Open", symbol: "arrow.up.forward.app", shortcut: ["⌘", "O"]),
                    Descriptor(id: .copyPaths, title: "Copy paths", symbol: "doc.on.doc")]
        }
    }

    // MARK: Pure helpers behind the copy actions

    /// `[title](url)`; the title is the host when none is known.
    static func markdownLink(url: String, title: String?) -> String {
        let name = (title?.isEmpty == false ? title! : (URL(string: url)?.host ?? url))
            .replacingOccurrences(of: "]", with: "\\]")
        return "[\(name)](\(url))"
    }

    /// Joins lines with single spaces, trimming each.
    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func json(_ text: String, pretty: Bool) -> String? {
        guard let data = text.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        var options: JSONSerialization.WritingOptions = [.withoutEscapingSlashes]
        if pretty { options.formUnion([.prettyPrinted, .sortedKeys]) }
        return (try? JSONSerialization.data(withJSONObject: object, options: options)).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// The registrable part of a host: "www.apple.com" → "apple.com", "news.bbc.co.uk" → "bbc.co.uk".
    static func registrableHost(_ host: String) -> String {
        var labels = host.lowercased().split(separator: ".").map(String.init)
        if labels.first == "www" { labels.removeFirst() }
        guard labels.count > 2 else { return labels.joined(separator: ".") }
        let tld = labels[labels.count - 1], second = labels[labels.count - 2]
        let keep = (tld.count == 2 && ["co", "com", "org", "net", "ac", "gov", "edu"].contains(second)) ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }
}
