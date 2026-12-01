import AppKit
import Foundation
import Testing
@testable import QalmCore

/// The substrings of `code` tinted as `kind`.
private func words(_ code: String, _ language: String?, _ kind: CodeTint.TokenKind) -> [String] {
    let text = code as NSString
    return CodeTint.tokens(code, language: language).filter { $0.kind == kind }.map { text.substring(with: $0.range) }
}

struct CodeTintTests {
    @Test func swift() {
        let code = """
        import SwiftUI
        // A comment with "quotes" and 42
        @MainActor struct Row: View {
            let count = 0x1F + 3.5e-2
            var body: some View { Text("Count \\(count)") }
        }
        /* block
           comment */ let done = true
        """
        #expect(words(code, "swift", .keyword) == ["import", "@MainActor", "struct", "let", "var", "some", "let", "true"])
        #expect(words(code, "swift", .type) == ["SwiftUI", "Row", "View", "View", "Text"])
        #expect(words(code, "swift", .string) == ["\"Count \\(count)\""])
        #expect(words(code, "swift", .number) == ["0x1F", "3.5e-2"])
        #expect(words(code, "swift", .comment) == ["// A comment with \"quotes\" and 42", "/* block\n   comment */"])
    }

    @Test func pythonTripleQuotesAndHashComments() {
        let code = "def f(x):\n    \"\"\"Doc with 'quote'\n    and # no comment\"\"\"\n    return x  # done\n"
        #expect(words(code, "python", .keyword) == ["def", "return"])
        #expect(words(code, "python", .string) == ["\"\"\"Doc with 'quote'\n    and # no comment\"\"\""])
        #expect(words(code, "python", .comment) == ["# done"])
    }

    @Test func shellHashIsACommentOnlyAtAWordStart() {
        let code = "#!/bin/sh\necho \"$# args\" ${#name} # trailing\nif [ -n \"$1\" ]; then echo 'it''s'; fi\n"
        #expect(words(code, "shell", .comment) == ["#!/bin/sh", "# trailing"])
        #expect(words(code, "shell", .keyword) == ["echo", "if", "then", "echo", "fi"])
        #expect(words(code, "shell", .string) == ["\"$# args\"", "\"$1\"", "'it'", "'s'"])
        #expect(words(code, nil, .comment).first == "#!/bin/sh")   // guessed from the shebang
    }

    @Test func sqlKeywordsIgnoreCase() {
        let code = "select name, count(*) from users -- comment\nWHERE age >= 18 and city = 'Oslo';"
        #expect(words(code, "sql", .keyword) == ["select", "count", "from", "WHERE", "and"])
        #expect(words(code, "sql", .comment) == ["-- comment"])
        #expect(words(code, "sql", .string) == ["'Oslo'"])
        #expect(words(code, "sql", .number) == ["18"])
        #expect(words(code, "sql", .type).isEmpty)
    }

    @Test func jsonStringsNumbersAndLiterals() {
        let code = "{\"a\": [1, -2.5, 3e10], \"b\": true, \"c\": null, \"d\": \"x // y\"}"
        #expect(CodeTint.guessLanguage(code) == "json")
        #expect(words(code, nil, .string) == ["\"a\"", "\"b\"", "\"c\"", "\"d\"", "\"x // y\""])
        #expect(words(code, nil, .number) == ["1", "2.5", "3e10"])
        #expect(words(code, nil, .keyword) == ["true", "null"])
        #expect(words(code, nil, .comment).isEmpty)
    }

    @Test func htmlTagsAttributesAndProse() {
        let code = "<!-- note --><p class=\"lead\" id='x'>Don't &amp; won't</p>"
        #expect(CodeTint.guessLanguage(code) == "html")
        #expect(words(code, "html", .comment) == ["<!-- note -->"])
        #expect(words(code, "html", .keyword) == ["p", "p"])
        #expect(words(code, "html", .type) == ["class", "id"])
        #expect(words(code, "html", .string) == ["\"lead\"", "'x'"])   // apostrophes in text are not strings
        #expect(words(code, "html", .number) == ["&amp;"])
    }

    @Test func otherLanguages() {
        #expect(words("fn main() { let mut v: Vec<&'a str> = Vec::new(); }", "rust", .keyword) == ["fn", "let", "mut"])
        #expect(words("fn f<'a>(x: &'a str) {}", "rust", .string).isEmpty)   // lifetimes are not strings
        #expect(words("package main\nfunc main() { x := 10 }", "go", .keyword) == ["package", "func"])
        #expect(words("#include <stdio.h>\nint main(void) { return 0; }", "c", .keyword) == ["#include", "int", "void", "return"])
        #expect(words("const f = async (x) => { await g(`t ${x}\nmore`) }", "ts", .string) == ["`t ${x}\nmore`"])
        #expect(words("const f = 1", "typescript", .keyword) == ["const"])
    }

    @Test func numbersInsideIdentifiersAreNot() {
        #expect(words("let x2 = abc123 + 4", "swift", .number) == ["4"])
        #expect(words("let v = 1_000_000 + 0b1010 + .5", "swift", .number) == ["1_000_000", "0b1010", ".5"])
    }

    @Test func unterminatedStringsStopAtTheLineEnd() {
        let code = "let a = \"open\nlet b = 1"
        #expect(words(code, "swift", .string) == ["\"open"])
        #expect(words(code, "swift", .number) == ["1"])
    }

    @Test func caps() {
        let lines = Array(repeating: "let x = 1", count: CodeTint.maxLines).joined(separator: "\n")
        #expect(CodeTint.isTintable(lines))
        #expect(!CodeTint.tokens(lines, language: "swift").isEmpty)
        let tooManyLines = lines + "\nlet y = 2"
        #expect(!CodeTint.isTintable(tooManyLines))
        #expect(CodeTint.tokens(tooManyLines, language: "swift").isEmpty)
        let tooBig = String(repeating: "a", count: CodeTint.maxBytes + 1)
        #expect(!CodeTint.isTintable(tooBig))
        #expect(CodeTint.tokens(tooBig, language: "swift").isEmpty)
        // Plain text comes back unchanged.
        #expect(String(CodeTint.attributed(tooManyLines, language: "swift").characters) == tooManyLines)
    }

    @Test func proseIsNotTinted() {
        #expect(CodeTint.tokens("Let me know if this works for you, it's fine.", language: "").isEmpty)
        #expect(CodeTint.guessLanguage("Let me know if this works for you.") == nil)
    }

    @Test func keywordCoverage() {
        let all = CodeTint.swift.union(CodeTint.js).union(CodeTint.python).union(CodeTint.go).union(CodeTint.rust)
            .union(CodeTint.c).union(CodeTint.shell).union(Set(CodeTint.sql.map { $0.lowercased() }))
        #expect(all.count >= 120)
    }

    @Test func languageNames() {
        #expect(CodeTint.canonicalLanguage("ZSH") == "shell")
        #expect(CodeTint.canonicalLanguage("tsx") == "javascript")
        #expect(CodeTint.canonicalLanguage("py") == "python")
        #expect(CodeTint.canonicalLanguage("plist") == "html")
        #expect(CodeTint.canonicalLanguage("cobol") == nil)
        #expect(CodeTint.guessLanguage("#!/usr/bin/env node\nconsole.log(1)") == "javascript")
        #expect(CodeTint.guessLanguage("#!/usr/bin/env python3\nprint(1)") == "python")
    }

    @Test func tokensAreOrderedAndInBounds() {
        let samples = ["let a = \"x\" // c", "<a href='b'>c</a>", "SELECT 1 -- x", "{\"k\": [1, 2]}", "\"", "'", "/*", "0x", "#"]
        for sample in samples {
            let length = (sample as NSString).length
            var last = 0
            for token in CodeTint.tokens(sample, language: nil) + CodeTint.tokens(sample, language: "swift") {
                #expect(token.range.location >= 0 && NSMaxRange(token.range) <= length, "\(sample)")
                _ = last
                last = NSMaxRange(token.range)
            }
            let ordered = CodeTint.tokens(sample, language: "swift").map(\.range.location)
            #expect(ordered == ordered.sorted(), "\(sample)")
        }
    }
}
