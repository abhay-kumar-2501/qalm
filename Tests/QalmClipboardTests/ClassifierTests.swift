import Foundation
import Testing
@testable import QalmClipboard

/// Design spec 6.2: one fixture table of strings → flavours, near-misses included.
struct ClassifierTests {
    static let home = NSHomeDirectory()
    static let existing: Set<String> = ["/Users/me/Report.pdf", "/tmp", home + "/Documents/notes.txt"]
    static func exists(_ path: String) -> Bool { existing.contains(path) }

    static let swiftFunction = """
    func snap(_ action: SnapAction) -> CGRect {
        guard let screen = NSScreen.main else { return .zero }
        return action.frame(in: screen.visibleFrame)
    }
    """

    static let pythonSnippet = """
    def greet(name):
        if name is None:
            return "hello"
        return f"hello {name}"
    """

    static let fixtures: [(String, ClipboardFlavor)] = [
        // Colours
        ("#559286", .color),
        ("#fff", .color),
        ("#FFAA0080", .color),
        ("  #559286\n", .color),
        ("rgb(85, 146, 134)", .color),
        ("rgba(85,146,134,0.5)", .color),
        ("rgb(85 146 134 / 50%)", .color),
        ("hsl(168, 26%, 45%)", .color),
        ("hsla(168deg 26% 45% / 0.4)", .color),
        ("Color(red: 0.33, green: 0.57, blue: 0.53)", .color),
        ("Color(.sRGB, red: 1, green: 0.5, blue: 0, opacity: 0.8)", .color),
        // Colour near-misses
        ("#12345", .text),
        ("#GGGGGG", .text),
        ("#hashtag", .text),
        ("rgb(300, 0, 0)", .text),
        ("rgb(1, 2)", .text),
        ("Color(red: 2, green: 0, blue: 0)", .text),
        // Links
        ("https://apple.com/macos", .link),
        ("http://example.org/path?q=1&r=two#frag", .link),
        ("https://www.bbc.co.uk/news", .link),
        ("mailto:someone@example.com", .link),
        ("http://localhost:8080/api", .link),
        // Link near-misses
        ("Read this: https://apple.com/macos today", .text),
        ("apple.com", .text),
        ("https://", .text),
        ("ftp://files.example.com/a.zip", .text),
        // Email and phone
        ("someone@example.com", .email),
        ("first.last+tag@sub.example.co.uk", .email),
        ("+1 (555) 123-4567", .phone),
        ("+44 20 7946 0958", .phone),
        ("email me at someone@example.com", .text),
        // Code
        (swiftFunction, .code),
        (pythonSnippet, .code),
        ("#!/bin/sh\necho hello", .code),
        ("{\"name\": \"qalm\", \"version\": 3}", .code),
        ("[\n  {\"id\": 1},\n  {\"id\": 2}\n]", .code),
        ("let x = 1;\nlet y = (x + 2);", .code),
        ("SELECT id, name\nFROM users WHERE (id = 3);", .code),
        ("<ul>\n  <li>One</li>\n  <li>Two</li>\n</ul>", .code),
        // Code near-misses
        ("I said {hello} to her (twice).\nThen I left.", .text),
        ("{not json, just braces}", .text),
        ("If you return for the class, let me know\nwhile I am here.", .text),
        ("func", .text),
        ("Shopping list:\n  eggs\n  milk\n  bread", .text),
        ("[1]", .text),
        // Numbers
        ("42", .number),
        ("-3.14", .number),
        ("1,234,567.89", .number),
        ("6.02e23", .number),
        ("€12.50", .number),
        ("75%", .number),
        ("42 kg", .number),
        ("120 km/h", .number),
        ("2024", .number),
        ("12 monkeys ran", .text),
        ("1.2.3", .text),
        // Paths
        ("/Users/me/Report.pdf", .path),
        ("/tmp", .path),
        ("~/Documents/notes.txt", .path),
        ("/Users/me/Missing.pdf", .text),
        ("~/nowhere/at/all", .text),
        ("/not a path\n/second line", .text),
        // Plain text
        ("Hello world", .text),
        ("Team address · 221B Baker Street", .text),
        ("", .text),
        ("   ", .text),
    ]

    @Test func fixtureTable() {
        #expect(Self.fixtures.count >= 60)
        for (input, expected) in Self.fixtures {
            let result = ClipboardClassifier.classify(kind: .text, preview: input.clipboardPreview, plain: input,
                                                      fileExists: Self.exists)
            #expect(result.flavor == expected, "\(input.debugDescription) → \(result.flavor), expected \(expected)")
        }
    }

    @Test func codeCarriesItsLanguage() {
        let swift = ClipboardClassifier.classify(kind: .text, preview: "", plain: Self.swiftFunction, fileExists: Self.exists)
        #expect(swift == .init(flavor: .code, language: "swift"))
        let json = ClipboardClassifier.classify(kind: .text, preview: "", plain: "{\"a\": [1, 2]}", fileExists: Self.exists)
        #expect(json.language == "json")
        let shell = ClipboardClassifier.classify(kind: .text, preview: "", plain: "#!/bin/zsh\nls -la", fileExists: Self.exists)
        #expect(shell.language == "shell")
    }

    @Test func nonTextKindsMapDirectly() {
        #expect(ClipboardClassifier.classify(kind: .image, preview: "Image", plain: nil).flavor == .image)
        #expect(ClipboardClassifier.classify(kind: .files, preview: "a.pdf", plain: nil).flavor == .files)
        // Rich text stays rich even when its plain text looks like a link.
        #expect(ClipboardClassifier.classify(kind: .richText, preview: "https://apple.com", plain: "https://apple.com").flavor == .richText)
    }

    @Test func previewIsUsedWhenThereIsNoPlainText() {
        #expect(ClipboardClassifier.classify(kind: .text, preview: "#559286", plain: nil).flavor == .color)
    }

    @Test func jsonOverTheSizeCapIsNotParsed() {
        let big = "[" + Array(repeating: "\"xxxxxxxxxxxxxxxx\"", count: 16_000).joined(separator: ",") + "]"
        #expect(big.utf8.count > ClipboardClassifier.maxJSONBytes)
        #expect(!ClipboardClassifier.isJSON(big))
        #expect(ClipboardClassifier.isJSON("[\"a\", \"b\"]"))
    }

    @Test func colourStringsLongerThan64AreNotColours() {
        let long = "Color(red: 0.333333333333, green: 0.5777777777777, blue: 0.533333333333333)"
        #expect(long.count > 64)
        #expect(ClipboardClassifier.classify(kind: .text, preview: long, plain: long).flavor != .color)
    }
}
