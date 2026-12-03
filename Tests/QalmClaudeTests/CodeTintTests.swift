import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmClaude

/// Chat code blocks go through Core's `CodeTint`; the scanner itself is tested in QalmCoreTests.
@MainActor @Suite struct ChatCodeTintTests {
    /// (text, colour or emphasis) of each tinted run.
    private func runs(_ code: String, _ tag: String?) -> [String] {
        let value = MarkdownRenderCache.tinted(code, language: CodeTint.language(for: tag))
        return value.runs.compactMap { run in
            let text = String(value[run.range].characters)
            if run.inlinePresentationIntent == .stronglyEmphasized { return "number:\(text)" }
            switch run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] {
            case Color.indigo?: return "keyword:\(text)"
            case Color.teal?: return "string:\(text)"
            case Color.secondary?: return "comment:\(text)"
            default: return nil
            }
        }
    }

    @Test func fenceTags() {
        #expect(CodeTint.language(for: "swift") == "swift")
        #expect(CodeTint.language(for: "Python") == "python")
        #expect(CodeTint.language(for: "py") == "python")
        for tag in ["js", "jsx", "ts", "tsx", "typescript", "mjs"] { #expect(CodeTint.language(for: tag) == "javascript") }
        #expect(CodeTint.language(for: "JSON") == "json")
        for tag in ["bash", "sh", "zsh", "shell", "console"] { #expect(CodeTint.language(for: tag) == "shell") }
        // Languages chat gains from Core's tinter.
        #expect(CodeTint.language(for: "rust") == "rust")
        #expect(CodeTint.language(for: "go") == "go")
        #expect(CodeTint.language(for: "sql") == "sql")
        #expect(CodeTint.language(for: "cpp") == "c")
        #expect(CodeTint.language(for: "html") == "html")
        // No tag or an unknown one stays plain: chat never guesses.
        #expect(CodeTint.language(for: "brainfuck") == nil)
        #expect(CodeTint.language(for: "") == nil)
        #expect(CodeTint.language(for: nil) == nil)
    }

    @Test func swiftUsesTheChatPalette() {
        #expect(runs("let x = 42 // note", "swift") == ["keyword:let", "number:42", "comment:// note"])
        #expect(runs("print(\"hi\")", "swift") == ["string:\"hi\""])
    }

    @Test func untaggedAndUnknownStayPlain() {
        #expect(runs("let x = 42", nil).isEmpty)
        #expect(runs("let x = 42", "brainfuck").isEmpty)
        #expect(String(MarkdownRenderCache.tinted("a\nb", language: nil).characters) == "a\nb")
    }

    @Test func textIsUnchanged() {
        let code = "fn main() { let s = \"é ✓\"; } // done"
        #expect(String(MarkdownRenderCache.tinted(code, language: "rust").characters) == code)
    }

    /// Budget: a block over Core's caps (400 lines / 32 KB) is not scanned at all.
    @Test func oversizeBlocksAreNotScanned() {
        let ok = (0..<CodeTint.maxLines).map { "let x\($0) = 1" }.joined(separator: "\n")
        let big = (0...CodeTint.maxLines).map { "let x\($0) = 1" }.joined(separator: "\n")
        #expect(!runs(ok, "swift").isEmpty)
        #expect(runs(big, "swift").isEmpty)
    }
}
