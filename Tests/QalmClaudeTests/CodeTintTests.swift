import Foundation
import Testing
@testable import QalmClaude

@Suite struct CodeTintTests {
    private func tint(_ code: String, _ language: CodeTint.Language) -> [String] {
        CodeTint.tokens(in: code, language: language).map { "\($0.0):\($0.1)" }
    }

    @Test func languageMapping() {
        #expect(CodeTint.language(for: "swift") == .swift)
        #expect(CodeTint.language(for: "Python") == .python)
        #expect(CodeTint.language(for: "py") == .python)
        for tag in ["javascript", "js", "jsx", "typescript", "ts", "tsx", "mjs"] {
            #expect(CodeTint.language(for: tag) == .javascript)
        }
        #expect(CodeTint.language(for: "JSON") == .json)
        #expect(CodeTint.language(for: "jsonc") == .json)
        for tag in ["bash", "sh", "zsh", "shell", "console"] {
            #expect(CodeTint.language(for: tag) == .bash)
        }
        #expect(CodeTint.language(for: "rust") == nil)
        #expect(CodeTint.language(for: "") == nil)
        #expect(CodeTint.language(for: nil) == nil)
    }

    @Test func swiftBasics() {
        #expect(tint("let x = 42 // note", .swift) == ["keyword:let", "number:42", "comment:// note"])
        #expect(tint("print(\"hi \\\"you\\\"\")", .swift) == ["string:\"hi \\\"you\\\"\""])
        #expect(tint("/* a\nb */ func", .swift) == ["comment:/* a\nb */", "keyword:func"])
        #expect(tint("/* open", .swift) == ["comment:/* open"])
        #expect(tint("let s = \"\"\"\nline \"q\"\n\"\"\" + x", .swift)
            == ["keyword:let", "string:\"\"\"\nline \"q\"\n\"\"\""])
    }

    @Test func numbers() {
        #expect(tint("0x1F + 1_000 + 3.14e-2 + 7", .swift) == ["number:0x1F", "number:1_000", "number:3.14e-2", "number:7"])
        #expect(tint("x1 = 2", .swift) == ["number:2"])
        #expect(tint("1...3", .swift) == ["number:1", "number:3"])
    }

    @Test func identifiersContainingKeywordsAreNotTinted() {
        #expect(tint("letter lettuce let ifx x_in", .swift) == ["keyword:let"])
        #expect(tint("return_value returned", .python).isEmpty)
    }

    @Test func python() {
        let code = "def f(): # hi\n  return 'a' + \"\"\"b\nc\"\"\" or None"
        #expect(tint(code, .python) == [
            "keyword:def", "comment:# hi", "keyword:return", "string:'a'",
            "string:\"\"\"b\nc\"\"\"", "keyword:or", "keyword:None",
        ])
    }

    @Test func javascript() {
        let code = "const s = `a ${b}\nc`; /* x\ny */ let n = 1; // end"
        #expect(tint(code, .javascript) == [
            "keyword:const", "string:`a ${b}\nc`", "comment:/* x\ny */", "keyword:let", "number:1", "comment:// end",
        ])
        #expect(tint("'it\\'s' \"q\"", .javascript) == ["string:'it\\'s'", "string:\"q\""])
    }

    @Test func json() {
        let code = "{\"a\": true, \"b\": [1, 2.5, -3], \"c\": null, \"d\": false}"
        #expect(tint(code, .json) == [
            "string:\"a\"", "keyword:true", "string:\"b\"", "number:1", "number:2.5", "number:3",
            "string:\"c\"", "keyword:null", "string:\"d\"", "keyword:false",
        ])
        // JSON has no comments.
        #expect(tint("// x", .json).isEmpty)
    }

    @Test func bashComments() {
        #expect(tint("echo hi # comment\nx=$#\necho a#b", .bash) == ["keyword:echo", "comment:# comment", "keyword:echo"])
        #expect(tint("#!/bin/bash\nif true; then", .bash) == ["comment:#!/bin/bash", "keyword:if", "keyword:then"])
        #expect(tint("echo 'a # b' \"c\"", .bash) == ["keyword:echo", "string:'a # b'", "string:\"c\""])
    }

    @Test func unterminatedStringEndsAtLineEnd() {
        #expect(tint("let a = \"abc\nlet b = 1", .swift) == ["keyword:let", "string:\"abc", "keyword:let", "number:1"])
        #expect(tint("x = 'abc\ny = 2", .python) == ["string:'abc", "number:2"])
    }

    @Test func spansAreOrderedAndDoNotOverlap() {
        let code = "let a = \"x\" // c\nvar b = 0x10\n/* z */"
        let spans = CodeTint.spans(in: code, language: .swift)
        #expect(spans.map(\.token) == [.keyword, .string, .comment, .keyword, .number, .comment])
        for pair in zip(spans, spans.dropFirst()) {
            #expect(pair.0.range.upperBound <= pair.1.range.lowerBound)
        }
    }

    @Test func tooManyLinesReturnsNoSpans() {
        let ok = (0..<400).map { "let x\($0) = 1" }.joined(separator: "\n")
        let big = (0..<401).map { "let x\($0) = 1" }.joined(separator: "\n")
        #expect(!CodeTint.spans(in: ok, language: .swift).isEmpty)
        #expect(CodeTint.spans(in: big, language: .swift).isEmpty)
        #expect(CodeTint.maxLines == 400)
    }
}
