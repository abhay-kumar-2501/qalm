import Foundation
import Testing
@testable import QalmCore

@MainActor @Suite struct CommandSectioningTests {
    @Test func sectionsFollowTheFixedOrderAndKeepMergeOrderInside() {
        let items = [
            cmd("launcher.files:a", 0.8), cmd("launcher.apps:safari", 0.7), cmd("windows.commands:left", 0.6),
            cmd("launcher.apps:mail", 0.5), cmd("launcher.emoji:🔥", 0.4), cmd("launcher.quicklinks:gh", 0.3),
            cmd("capture:snippet.sig", 0.2),
        ]
        let sections = CommandSectioning.sections(from: items)
        #expect(sections.map(\.id) == ["apps", "commands", "links", "files", "emoji", "snippets"])
        #expect(sections[0].items.map(\.id) == ["launcher.apps:safari", "launcher.apps:mail"])
        #expect(sections.map(\.title) == ["Apps", "Commands", "Quicklinks and scripts", "Files", "Emoji and symbols", "Snippets"])
    }

    @Test func emptySectionsAreDropped() {
        #expect(CommandSectioning.sections(from: []).isEmpty)
        let sections = CommandSectioning.sections(from: [cmd("launcher.files:a", 0.5)])
        #expect(sections.map(\.id) == ["files"])
    }

    @Test func eachSectionIsCapped() {
        let apps = (0..<10).map { cmd("launcher.apps:\($0)", 0.8 - Double($0) * 0.01) }
        let commands = (0..<12).map { cmd("control.system:\($0)", 0.5 - Double($0) * 0.01) }
        let emoji = (0..<40).map { cmd("launcher.emoji:\($0)", 0.3) }
        let sections = CommandSectioning.sections(from: apps + commands + emoji)
        #expect(sections.first { $0.id == "apps" }?.items.count == 6)
        #expect(sections.first { $0.id == "commands" }?.items.count == 8)
        #expect(sections.first { $0.id == "emoji" }?.items.count == 32)
        #expect(CommandGroup.files.cap == 8 && CommandGroup.links.cap == 6 && CommandGroup.snippets.cap == 8)
    }

    @Test func topHitNeedsTheThreshold() {
        let below = CommandSectioning.sections(from: [cmd("launcher.apps:a", 0.89)])
        #expect(below.map(\.id) == ["apps"])
        let at = CommandSectioning.sections(from: [cmd("launcher.apps:a", 0.90), cmd("launcher.apps:b", 0.5)])
        #expect(at.map(\.id) == ["top", "apps"])
        #expect(at[0].items.map(\.id) == ["launcher.apps:a"])
        #expect(at[0].title == "Top hit")
        #expect(at[1].items.map(\.id) == ["launcher.apps:b"])
    }

    @Test func theTopHitsSectionMovesDirectlyUnderIt() {
        let items = [cmd("launcher.files:report", 0.97), cmd("launcher.apps:pages", 0.6), cmd("windows.commands:left", 0.5),
                     cmd("launcher.files:notes", 0.4)]
        let sections = CommandSectioning.sections(from: items)
        #expect(sections.map(\.id) == ["top", "files", "apps", "commands"])
        #expect(sections[1].items.map(\.id) == ["launcher.files:notes"])
    }

    @Test func topHitSkipsFallbacks() {
        let sections = CommandSectioning.sections(from: [cmd("claude.ask:q", 5, fallback: true), cmd("launcher.apps:a", 0.5)])
        #expect(sections.map(\.id) == ["apps", "fallback"])
    }

    @Test func fallbackIsLastAndSingleWithoutHeader() {
        let items = [cmd("claude.ask:first", 0, fallback: true), cmd("launcher.apps:a", 0.95),
                     cmd("other.ask:second", 0, fallback: true), cmd("launcher.files:f", 0.4)]
        let sections = CommandSectioning.sections(from: items)
        #expect(sections.last?.kind == .fallback)
        #expect(sections.last?.items.map(\.id) == ["claude.ask:first"])
        #expect(sections.last?.title == nil)
        #expect(sections.filter { $0.kind == .fallback }.count == 1)
        #expect(CommandSectioning.flatten(sections).filter(\.isFallback).count == 1)
    }

    @Test func snippetRowsOfCaptureGroupApart() {
        #expect(CommandGroup.default(forItemID: "capture:snippet.sig") == .snippets)
        #expect(CommandGroup.default(forItemID: "capture:ocr") == .commands)
        #expect(CommandGroup.default(forItemID: "launcher.calculator:1") == .answers)
        #expect(CommandGroup.default(forItemID: "launcher.livequeries:x") == .files)
        #expect(CommandGroup.default(forItemID: "launcher.scripts:x") == .links)
        // An explicit group wins.
        #expect(cmd("capture:snippet.sig", 0.5, group: .commands).resolvedGroup == .commands)
        let sections = CommandSectioning.sections(from: [cmd("capture:snippet.a", 0.5), cmd("capture:ocr", 0.4)])
        #expect(sections.map(\.id) == ["commands", "snippets"])
    }

    @Test func flattenCountsTheHeroAsOneRow() {
        let sections = CommandSectioning.sections(from: [cmd("launcher.units:km", 0.99, preview: .answer(kmCard)),
                                                         cmd("windows.commands:left", 0.5)])
        #expect(CommandSectioning.flatten(sections).map(\.id) == ["launcher.units:km", "windows.commands:left"])
    }

    @Test func sectionJumpMovesBetweenSectionStartsAndWraps() {
        let sections = [
            CommandSection(kind: .topHit, items: [cmd("a:1", 1)]),
            CommandSection(kind: .group(.apps), items: [cmd("a:2", 1), cmd("a:3", 1), cmd("a:4", 1)]),
            CommandSection(kind: .group(.files), items: [cmd("f:1", 1), cmd("f:2", 1)]),
        ]
        #expect(CommandSectioning.sectionJump(from: 0, delta: 1, in: sections) == 1)
        #expect(CommandSectioning.sectionJump(from: 2, delta: 1, in: sections) == 4)
        #expect(CommandSectioning.sectionJump(from: 5, delta: 1, in: sections) == 0)
        // Up from inside a section goes to its start first, then to the previous section.
        #expect(CommandSectioning.sectionJump(from: 3, delta: -1, in: sections) == 1)
        #expect(CommandSectioning.sectionJump(from: 1, delta: -1, in: sections) == 0)
        #expect(CommandSectioning.sectionJump(from: 0, delta: -1, in: sections) == 4)
        #expect(CommandSectioning.sectionJump(from: 0, delta: 1, in: []) == 0)
    }

    @Test func mergeLimitAndRankingDefaultsStay() {
        #expect(CommandSectioning.mergeLimit == 48)
        #expect(CommandRanking.maxRows == 9)
        let many = (0..<60).map { cmd("p:\($0)", Double($0) / 60) }
        #expect(CommandRanking.merge([many]).count == 9)
        #expect(CommandRanking.merge([many], limit: CommandSectioning.mergeLimit).count == 48)
    }
}
