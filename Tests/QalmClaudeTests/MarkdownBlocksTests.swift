import Foundation
import Testing
@testable import QalmClaude

@Suite struct MarkdownBlocksTests {
    private func kinds(_ s: String) -> [MarkdownBlock.Kind] { MarkdownBlocks.parse(s).map(\.kind) }

    @Test func paragraphJoinsLines() {
        let blocks = MarkdownBlocks.parse("  hello\nworld\n\nsecond")
        #expect(blocks.map(\.kind) == [.paragraph, .paragraph])
        #expect(blocks[0].text == "hello\nworld")
        #expect(blocks[1].text == "second")
    }

    @Test func headingsOneToFour() {
        let blocks = MarkdownBlocks.parse("# One\n\n## Two\n\n### Three\n\n#### Four ##")
        #expect(blocks.map(\.kind) == [.heading(1), .heading(2), .heading(3), .heading(4)])
        #expect(blocks.map(\.text) == ["One", "Two", "Three", "Four"])
    }

    @Test func deepHeadingsClamp() {
        let blocks = MarkdownBlocks.parse("##### Five\n\n###### Six")
        #expect(blocks.map(\.kind) == [.heading(4), .heading(4)])
        #expect(blocks[1].text == "Six")
    }

    @Test func hashtagIsParagraph() {
        #expect(kinds("#hashtag") == [.paragraph])
        #expect(kinds("####### seven") == [.paragraph])
        #expect(kinds("#") == [.heading(1)])
    }

    @Test func bulletList() {
        let blocks = MarkdownBlocks.parse("- one\n* two\n+ three")
        #expect(blocks.count == 1)
        #expect(blocks[0].kind == .list)
        #expect(blocks[0].items.map(\.text) == ["one", "two", "three"])
        #expect(blocks[0].items.allSatisfy { !$0.ordered && $0.number == nil && $0.task == nil && $0.level == 0 })
    }

    @Test func orderedListNumbers() {
        let items = MarkdownBlocks.parse("1. one\n2) two\n10. ten\n- bullet")[0].items
        #expect(items.map(\.number) == [1, 2, 10, nil])
        #expect(items.map(\.ordered) == [true, true, true, false])
        #expect(items.map(\.text) == ["one", "two", "ten", "bullet"])
    }

    @Test func nestedLevels() {
        let items = MarkdownBlocks.parse("- a\n  - b\n    - c\n\t- d")[0].items
        #expect(items.map(\.level) == [0, 1, 1, 1])
        #expect(items.map(\.text) == ["a", "b", "c", "d"])
    }

    @Test func taskItems() {
        let items = MarkdownBlocks.parse("- [ ] todo\n- [x] done\n- [X] Done\n- [x]\n- plain")[0].items
        #expect(items.map(\.task) == [false, true, true, true, nil])
        #expect(items.map(\.text) == ["todo", "done", "Done", "", "plain"])
    }

    @Test func listContinuationAndEnd() {
        let blocks = MarkdownBlocks.parse("- first\n  continued\n- second\nplain")
        #expect(blocks.map(\.kind) == [.list, .paragraph])
        #expect(blocks[0].items.map(\.text) == ["first continued", "second"])
        #expect(blocks[1].text == "plain")
    }

    @Test func blockquoteMultiLine() {
        let blocks = MarkdownBlocks.parse("> one\n>two\n>\n> three\nafter")
        #expect(blocks.map(\.kind) == [.blockquote, .paragraph])
        #expect(blocks[0].text == "one\ntwo\n\nthree")
        #expect(blocks[1].text == "after")
    }

    @Test func tableWithAlignmentAndRows() throws {
        let src = "| Name | Age | City |\n|:--|:-:|--:|\n| Ann | 30 | Oslo |\n| Bob | 25 |"
        let blocks = MarkdownBlocks.parse(src)
        #expect(blocks.map(\.kind) == [.table])
        let table = try #require(blocks[0].table)
        #expect(table.header == ["Name", "Age", "City"])
        #expect(table.alignments == [.leading, .center, .trailing])
        #expect(table.rows == [["Ann", "30", "Oslo"], ["Bob", "25", ""]])
    }

    @Test func tableWithoutOuterPipesAndEscapes() throws {
        let src = "a | b\n--- | ---\nx \\| y | z | extra"
        let table = try #require(MarkdownBlocks.parse(src).first?.table)
        #expect(table.header == ["a", "b"])
        #expect(table.alignments == [.leading, .leading])
        #expect(table.rows == [["x | y", "z"]])
    }

    @Test func rules() {
        #expect(kinds("---\n\n***\n\n___\n\n- - -") == [.rule, .rule, .rule, .rule])
        #expect(MarkdownBlocks.parse("---")[0].text == "")
        #expect(kinds("--") == [.paragraph])
    }

    @Test func ruleUnderParagraphIsStillARule() {
        let blocks = MarkdownBlocks.parse("Some text\n---")
        #expect(blocks.map(\.kind) == [.paragraph, .rule])
        #expect(blocks[0].text == "Some text")
    }

    @Test func closedCodeBlockWithLanguage() {
        let blocks = MarkdownBlocks.parse("```Swift title\nlet a = 1\n\nlet b = 2\n```\nafter")
        #expect(blocks.map(\.kind) == [.code(language: "swift", isOpen: false), .paragraph])
        #expect(blocks[0].text == "let a = 1\n\nlet b = 2")
        #expect(blocks[1].text == "after")
    }

    @Test func codeWithoutLanguageAndTildes() {
        let blocks = MarkdownBlocks.parse("~~~\n# not a heading\n~~~")
        #expect(blocks.map(\.kind) == [.code(language: nil, isOpen: false)])
        #expect(blocks[0].text == "# not a heading")
        // A shorter fence inside a longer one does not close it.
        let long = MarkdownBlocks.parse("````\n```\n````")
        #expect(long.map(\.kind) == [.code(language: nil, isOpen: false)])
        #expect(long[0].text == "```")
    }

    @Test func unfinishedFenceThenClosed() {
        let open = MarkdownBlocks.parse("```swift\nlet a = 1")
        #expect(open.map(\.kind) == [.code(language: "swift", isOpen: true)])
        #expect(open[0].text == "let a = 1")
        let closed = MarkdownBlocks.parse("```swift\nlet a = 1\n```")
        #expect(closed.map(\.kind) == [.code(language: "swift", isOpen: false)])
        #expect(closed[0].text == "let a = 1")
        #expect(open[0].id == closed[0].id)
    }

    @Test func fenceAloneAtTailIsOpenAndEmpty() {
        let blocks = MarkdownBlocks.parse("text\n\n```")
        #expect(blocks.map(\.kind) == [.paragraph, .code(language: nil, isOpen: true)])
        #expect(blocks[1].text == "")
        #expect(kinds("```python\n") == [.code(language: "python", isOpen: true)])
        #expect(MarkdownBlocks.parse("```python\n")[0].text == "")
    }

    @Test func unfinishedListTail() {
        let dash = MarkdownBlocks.parse("- one\n-")[0].items
        #expect(dash.map(\.text) == ["one", ""])
        let ordered = MarkdownBlocks.parse("1. a\n2.")[0].items
        #expect(ordered.map(\.number) == [1, 2])
        #expect(ordered.map(\.text) == ["a", ""])
        #expect(kinds("- ") == [.list])
    }

    @Test func unfinishedTableStaysParagraph() {
        #expect(kinds("| a | b |") == [.paragraph])
        #expect(kinds("| a | b |\n|") == [.paragraph])
        #expect(kinds("| a | b |\n|--") == [.paragraph])
        #expect(kinds("| a | b |\n| --- |") == [.paragraph])
        #expect(kinds("| a | b |\n| --- | --- |") == [.table])
        #expect(MarkdownBlocks.parse("| a | b |\n|---|---|\n| 1")[0].table?.rows == [["1", ""]])
    }

    @Test func paragraphEndsAtTable() {
        let blocks = MarkdownBlocks.parse("intro\n| a | b |\n|---|---|\n| 1 | 2 |")
        #expect(blocks.map(\.kind) == [.paragraph, .table])
    }

    @Test func idsAreIndexPlusKindTag() {
        #expect(MarkdownBlocks.parse("# Title\n\nSome text").map(\.id) == ["0-h", "1-p"])
        #expect(MarkdownBlocks.parse("# Title\n\nSome text that grows\n\n- item").map(\.id) == ["0-h", "1-p", "2-list"])
        let all = MarkdownBlocks.parse("> q\n\n| a |\n|---|\n\n---\n\n```\nx\n```")
        #expect(all.map(\.id) == ["0-quote", "1-table", "2-hr", "3-code"])
        #expect(all.map(\.index) == [0, 1, 2, 3])
    }

    @Test func idsStayStableWhileTheTailGrows() {
        let doc = """
        # Title

        Some intro text here.

        - one
        - two

        > quote line
        > second

        | a | b |
        |---|---|
        | 1 | 2 |

        ```swift
        let x = 1

        let y = 2
        ```

        ---

        1. first
        2. second

        Final paragraph with #hashtag.
        """
        let full = MarkdownBlocks.parse(doc)
        #expect(full.count == 9)
        var current = ""
        for ch in doc {
            current.append(ch)
            let part = MarkdownBlocks.parse(current)
            #expect(part.count <= full.count)
            for k in 0..<max(0, part.count - 1) {
                #expect(part[k].id == full[k].id)
                #expect(part[k].kind == full[k].kind)
            }
        }
    }

    @Test func sourceIsTheRawLines() {
        let src = "# T\n\n  para a\npara b\n\n- x\n  more\n- y\n\n```js\ncode\n```"
        let blocks = MarkdownBlocks.parse(src)
        #expect(blocks.map(\.source) == ["# T", "  para a\npara b", "- x\n  more\n- y", "```js\ncode\n```"])
    }

    @Test func windowsLineEndings() {
        let blocks = MarkdownBlocks.parse("# T\r\n\r\ntext\r\nmore")
        #expect(blocks.map(\.kind) == [.heading(1), .paragraph])
        #expect(blocks[1].text == "text\nmore")
    }

    @Test func emptyAndBlankInput() {
        #expect(MarkdownBlocks.parse("").isEmpty)
        #expect(MarkdownBlocks.parse("\n  \n\n").isEmpty)
    }
}
