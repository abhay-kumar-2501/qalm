import AppKit
import SwiftUI
import Testing
@testable import QalmCore

/// Each command bar view renders through `NSHostingView` and `ImageRenderer` without crashing.
@MainActor @Suite struct CommandBarRenderSmokeTests {
    func render<V: View>(_ view: V, width: CGFloat = CommandBarLayout.width, height: CGFloat = 400) {
        let host = NSHostingView(rootView: view.frame(width: width, height: height))
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        host.display()
        let renderer = ImageRenderer(content: view.frame(width: width, height: height))
        renderer.scale = 1
        #expect(renderer.nsImage != nil)
    }

    func model(_ items: [CommandItem], query: String = "q") -> CommandBarModel {
        let model = CommandBarModel()
        model.query = query
        model.sections = CommandSectioning.sections(from: items)
        return model
    }

    static let spec = MiniScreenSpec(aspect: 1.6, visible: CGRect(x: 0, y: 0.03, width: 1, height: 0.97),
                                     windows: [.init(frame: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.6), emphasis: .target)],
                                     ghost: CGRect(x: 0, y: 0.03, width: 0.5, height: 0.97))

    @Test func rootViewInEveryState() {
        let empty = CommandBarModel()
        empty.footerKeys = ["Space", "A", "V"]
        render(CommandBarView(model: empty), height: 96)

        let items = [cmd("launcher.units:km", 0.99, preview: .answer(kmCard)), cmd("windows.commands:left", 0.6, accessory: .shortcut(["⌃", "⌥", "←"])),
                     cmd("launcher.files:a", 0.5, preview: .file(URL(fileURLWithPath: #filePath))), cmd("claude.ask:q", 0, fallback: true)]
        let full = model(items)
        full.commandHeld = true
        full.toast = ActionBarStatus("Copied")
        render(CommandBarView(model: full), height: CommandBarLayout.maxHeight)

        let detail = model(items)
        detail.selection = 2
        detail.detailOpen = true
        detail.actionPanel.open([ActionPanelEntry(id: "a", title: "Open", symbol: "return", shortcut: ["↩"]) {}])
        render(CommandBarView(model: detail), height: CommandBarLayout.maxHeight)

        let emoji = model((0..<20).map { cmd("launcher.emoji:\($0)", 0.5, title: "😀  grin \($0)") }, query: ":gr")
        render(CommandBarView(model: emoji), height: 300)
    }

    @Test func fieldAndHero() {
        let m = model([cmd("control.dim:dim", 0.95, icon: .symbol("dim"), completion: "dim ")], query: "di")
        m.targetAppName = "Safari"
        render(CommandBarFieldView(model: m), height: 60)
        render(CommandBarHeroView(card: kmCard), height: 112)
        render(CommandBarHeroView(card: AnswerCard(leftValue: "2^10", leftCaption: "Expression", rightValue: "1024", rightCaption: "Result")), height: 112)
    }

    @Test func everyAccessory() {
        let accessories: [CommandAccessory] = [.shortcut(["⌃", "⌥", "←"]), .text("Yesterday"), .tag("On", .normal), .toggle(true),
                                               .toggle(false), .level(0.4), .swatch("#559286"), .countdown(Date().addingTimeInterval(300)), .checkmark]
        for accessory in accessories {
            render(CommandAccessoryView(accessory: accessory), width: 200, height: 40)
            render(CommandBarRowView(item: cmd("control.audio:x", 0.5, title: "Row", subtitle: "Sub", accessory: accessory),
                                     index: 0, selected: true, query: "ro", showsBadge: false, detailOpen: false, running: true,
                                     controlFocused: false, controlValue: nil, choiceIndex: nil), height: 40)
        }
    }

    @Test func inlineControls() {
        let slider = CommandInlineControl.slider(value: 40, range: 0...100, step: 6.25, detents: [0, 50, 100],
                                                 format: { "\(Int($0))%" }, set: { _ in })
        let choices = CommandInlineControl.choices(options: ["30 min", "1 h"], selected: 1, pick: { _ in })
        render(CommandInlineControlView(control: slider, value: 50, choice: nil), width: 260, height: 40)
        render(CommandInlineControlView(control: choices, value: nil, choice: nil), width: 260, height: 40)
    }

    @Test func everyPreview() {
        let file = URL(fileURLWithPath: #filePath)
        let previews: [CommandPreview] = [
            .file(file), .file(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")),
            .app(URL(fileURLWithPath: "/System/Applications/Calculator.app")),
            .text("let x = 1\nprint(x)", language: nil), .text("Plain prose.", language: ""),
            .color(hex: "#559286"), .image(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")),
            .facts(title: "Keep awake", symbol: "cup.and.saucer", rows: [CommandFact("State", "On")]),
            .miniScreen(Self.spec), .screens([Self.spec, Self.spec], caption: ["5 windows in 3 apps", "Saved 28 Nov"]),
            .custom({ AnyView(Text("Custom")) }), .answer(kmCard),
        ]
        for preview in previews {
            render(CommandBarDetailView(item: cmd("x:y", 0.5, title: "Item", preview: preview)),
                   width: CommandBarLayout.detailWidth, height: 420)
        }
        render(CommandBarDetailView(item: nil), width: CommandBarLayout.detailWidth, height: 300)
        render(CommandPreviewSkeleton(icon: .symbol("doc"), title: "Loading"), width: 200, height: 200)
    }
}

@MainActor @Suite struct CommandBarLatencyTests {
    /// Spec 8: keystroke → rows ≤ 8 ms on the main actor. Sectioning, frecency and the title
    /// highlight of 48 rows must fit well inside it.
    @Test func sectioningFrecencyAndHighlightOf48RowsUnder8ms() {
        let now = Date()
        let providers = ["launcher.apps", "launcher.files", "windows.commands", "control.system", "launcher.quicklinks", "capture"]
        var snapshots: [[CommandItem]] = []
        var records: [CommandUsageRecord] = []
        for (p, provider) in providers.enumerated() {
            snapshots.append((0..<8).map { i in
                cmd("\(provider):\(i)", 0.4 + Double((p * 8 + i) % 50) / 100, title: "Window arrangement item \(p) \(i) with words")
            })
            records += (0..<4).map { CommandUsageRecord(id: "\(provider):\($0)", title: "t", count: $0 + 1, lastUsed: now) }
        }
        func pass() -> Int {
            let sections = CommandBarController.sections(snapshots: snapshots, records: records, suggestions: [], now: now)
            var matched = 0
            for item in CommandSectioning.flatten(sections) {
                matched += CommandBarRules.matchedOffsets(query: "wai", title: item.title).count
            }
            return matched
        }
        _ = pass()   // warm up
        // CPU time of this thread (not wall time, so other load on the Mac doesn't count), and the
        // fastest of 9 runs (thread CPU time) so one slow run doesn't fail the test. A 2x slowdown still does.
        func threadCPUMilliseconds() -> Double {
            var ts = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
            return Double(ts.tv_sec) * 1000 + Double(ts.tv_nsec) / 1_000_000
        }
        var total = 0
        var samples: [Double] = []
        for _ in 0..<9 {
            let start = threadCPUMilliseconds()
            total += pass()
            samples.append(threadCPUMilliseconds() - start)
        }
        let best = samples.min() ?? .infinity
        #expect(total > 0)
        #expect(best < 8, "fastest pass took \(best) ms of CPU")
    }
}
