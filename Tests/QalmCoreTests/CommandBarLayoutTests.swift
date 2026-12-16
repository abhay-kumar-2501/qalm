import Foundation
import Testing
@testable import QalmCore

@MainActor @Suite struct CommandBarLayoutTests {
    @Test func spec32Numbers() {
        #expect(CommandBarLayout.width == 760)
        #expect(CommandBarPanel.width == 760)
        #expect(CommandBarLayout.fieldHeight == 60)
        #expect(CommandBarLayout.maxBodyHeight == 420)
        #expect(CommandBarLayout.rowHeight == 40)
        #expect(CommandBarLayout.sectionHeaderHeight == 24)
        #expect(CommandBarLayout.heroHeight == 112)
        #expect(CommandBarLayout.detailWidth == 440)
        #expect(CommandBarLayout.actionBarHeight == 36)
        #expect(CommandBarLayout.cornerRadius == 24)
        #expect(CommandBarLayout.maxHeight == 518)
        #expect(CommandBarLayout.listWidth(detailOpen: true) == 319)
        #expect(CommandBarLayout.listWidth(detailOpen: false) == 760)
    }

    @Test func theFrameStaysInsideTheVisibleAreaOnAShortScreen() {
        // 600 pt of visible height with the Dock below: the top sits 75% up, so 518 pt would run under the Dock.
        let visible = CGRect(x: 0, y: 70, width: 1000, height: 600)
        let top = visible.minY + visible.height * 0.75
        let frame = CommandBarLayout.fittedFrame(x: 120, top: top, height: CommandBarLayout.maxHeight, visible: visible)
        #expect(frame.height == CommandBarLayout.maxHeight)
        #expect(frame.minY >= visible.minY)
        #expect(frame.maxY <= visible.maxY)
        #expect(visible.contains(frame))
        // Smaller panels keep the usual top edge.
        let small = CommandBarLayout.fittedFrame(x: 120, top: top, height: 96, visible: visible)
        #expect(small.maxY == top)
        // Taller than the screen: it shrinks to fit.
        let tiny = CommandBarLayout.fittedFrame(x: 120, top: top, height: 518, visible: CGRect(x: 0, y: 0, width: 800, height: 400))
        #expect(tiny.height == 400)
        #expect(tiny.minY == 0)
    }

    @Test func theTopEdgeIsFixedWhileTheResultsGrowAndShrink() {
        let visible = CGRect(x: 0, y: 70, width: 1000, height: 600)
        let top = CommandBarLayout.topEdge(visible: visible)
        #expect(top <= visible.maxY)
        #expect(top - CommandBarLayout.maxHeight >= visible.minY)   // the tallest panel fits under it
        for height in [96, 334, CommandBarLayout.maxHeight] as [CGFloat] {
            let frame = CommandBarLayout.fittedFrame(x: 120, top: top, height: height, visible: visible)
            #expect(frame.maxY == top)
        }
        // A tall screen keeps the usual 75% line.
        let tall = CGRect(x: 0, y: 0, width: 1000, height: 1200)
        #expect(CommandBarLayout.topEdge(visible: tall) == 900)
    }

    @Test func theFrameIsClampedToANarrowScreen() {
        let visible = CGRect(x: 0, y: 0, width: 700, height: 800)
        let frame = CommandBarLayout.fittedFrame(x: 170, top: 600, height: 200, visible: visible)
        #expect(frame.minX == 0)
    }

    @Test func emptyQueryWithoutSuggestionsIsFieldPlusActionBar() {
        #expect(CommandBarLayout.height([]) == 96)
        #expect(CommandBarLayout.bodyHeight([]) == 0)
    }

    @Test func suggestionsAreFiveRowsAndAHeader() {
        let rows = (0..<5).map { cmd("launcher.apps:\($0)", 0) }
        let sections = [CommandSection(kind: .suggestions, items: rows)]
        // 6 + 24 + 5 × 40 + 6
        #expect(CommandBarLayout.bodyHeight(sections) == 236)
        #expect(CommandBarLayout.height(sections) == 334)   // 60 + 1 + 236 + 1 + 36
    }

    @Test func heightNeverExceedsTheMaximum() {
        let providers = ["launcher.files", "launcher.apps", "control.system", "launcher.quicklinks"]
        let many = (0..<48).map { cmd("\(providers[$0 % 4]):\($0)", 0.5) }
        let sections = CommandSectioning.sections(from: many)
        #expect(CommandBarLayout.height(sections) == CommandBarLayout.maxHeight)
        #expect(CommandBarLayout.bodyHeight(sections) == 420)
    }

    @Test func heroCardHeight() {
        let sections = CommandSectioning.sections(from: [cmd("launcher.units:km", 0.99, preview: .answer(kmCard)),
                                                         cmd("windows.commands:left", 0.5)])
        #expect(CommandBarLayout.heroItemID(sections) == "launcher.units:km")
        // 6 + (24 + 124) + (24 + 40) + 6
        #expect(CommandBarLayout.bodyHeight(sections) == 224)
    }

    @Test func firstAnswerIsTheHeroWithoutATopHit() {
        let sections = CommandSectioning.sections(from: [cmd("launcher.units:a", 0.8, preview: .answer(kmCard)),
                                                         cmd("launcher.units:b", 0.7, preview: .answer(kmCard))])
        #expect(CommandBarLayout.heroItemID(sections) == "launcher.units:a")
        // 6 + 24 + 124 + 40 + 6
        #expect(CommandBarLayout.bodyHeight(sections) == 200)
    }

    @Test func emojiGridRows() {
        let emoji = (0..<32).map { cmd("launcher.emoji:\($0)", 0.5) }
        let sections = CommandSectioning.sections(from: emoji)
        // 6 + 24 + 4 × 48 + 6
        #expect(CommandBarLayout.bodyHeight(sections, emojiGrid: true) == 228)
        #expect(CommandBarLayout.emojiGridRows(count: 9) == 2)
        #expect(CommandBarLayout.emojiGridRows(count: 100) == 4)
    }

    @Test func detailPaneGivesAShortListRoom() {
        let sections = CommandSectioning.sections(from: [cmd("launcher.files:a", 0.5)])
        #expect(CommandBarLayout.bodyHeight(sections) == 76)
        #expect(CommandBarLayout.bodyHeight(sections, detailOpen: true) == CommandBarLayout.detailMinBodyHeight)
    }

    @Test func resizeGrowsAtOnceAndShrinksLater() {
        #expect(CommandBarController.resizeStep(current: 96, target: 334) == .grow)
        #expect(CommandBarController.resizeStep(current: 334, target: 96) == .shrinkLater)
        #expect(CommandBarController.resizeStep(current: 334, target: 334.2) == .none)
    }
}
