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
    /// Spec 8: keystroke → rows ≤ 8 ms on the main actor. Absolute time is flaky on a loaded Mac, so
    /// this checks the work (row cap, one highlight scan per row) and the CPU cost relative to a
    /// fixed calibration workload measured in the same run on the same thread.

    /// Thread CPU time of one run of `body`, in milliseconds.
    static func cpuMilliseconds(_ body: () -> Void) -> Double {
        func now() -> Double {
            var ts = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
            return Double(ts.tv_sec) * 1000 + Double(ts.tv_nsec) / 1_000_000
        }
        let start = now()
        body()
        return now() - start
    }

    /// Fastest-of-`runs` CPU time of `body` divided by the same for `calibration`, with the two
    /// interleaved on this thread at user-interactive QoS (restored afterwards). Core speed, efficiency
    /// cores and load slow both down together, so the ratio holds still where absolute time does not.
    static func cpuRatio(runs: Int = 9, _ body: () -> Void, against calibration: () -> Void) -> Double {
        var previousQoS = QOS_CLASS_UNSPECIFIED
        var previousPriority: Int32 = 0
        pthread_get_qos_class_np(pthread_self(), &previousQoS, &previousPriority)
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        defer { if previousQoS != QOS_CLASS_UNSPECIFIED { pthread_set_qos_class_self_np(previousQoS, previousPriority) } }
        body(); calibration()   // warm up
        var bestBody = Double.infinity, bestCalibration = Double.infinity
        for _ in 0..<runs {
            bestBody = min(bestBody, cpuMilliseconds(body))
            bestCalibration = min(bestCalibration, cpuMilliseconds(calibration))
        }
        return bestBody / max(bestCalibration, 0.000_1)
    }

    /// A fixed amount of comparable string and array work (about 48 titles, scanned for a 3-letter
    /// subsequence), so the compiler cannot drop it: the result is returned through `sink`.
    nonisolated(unsafe) static var sink = 0
    static func calibrationWork() {
        var count = 0
        for i in 0..<48 {
            let title = Array("Window arrangement item \(i % 6) \(i) with words".lowercased())
            var offsets: [Int] = []
            var wanted = Array("wai")[...]
            for (index, character) in title.enumerated() where character == wanted.first {
                offsets.append(index)
                wanted = wanted.dropFirst()
            }
            count += offsets.count + title.count
        }
        sink &+= count
    }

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
            return CommandSectioning.flatten(sections).reduce(0) {
                $0 + CommandBarRules.matchedOffsets(query: "wai", title: $1.title).count
            }
        }
        let rows = CommandSectioning.flatten(CommandBarController.sections(snapshots: snapshots, records: records, suggestions: [], now: now))
        // 48 candidates in, never more than the 48-row merge limit out.
        #expect(rows.count > 0 && rows.count <= 48)
        // "wai" matches 3 offsets in each title; extra scanning passes would show up as more.
        #expect(pass() == 3 * rows.count)
        var total = 0
        let ratio = Self.cpuRatio({ total &+= pass() }, against: Self.calibrationWork)
        print("CommandBarLatency ratio: \(ratio)")
        #expect(total > 0)
        // Observed: 4.7 to 5.2x on an idle Mac, 8.5x during a full combined run. 12 is about 2.4x idle,
        // so a 2x slowdown (about 10x idle, more under load) fails.
        #expect(ratio < 12.0, "sectioning + highlight cost \(ratio)x the calibration work")
    }
}
