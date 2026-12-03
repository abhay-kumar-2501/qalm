import AppKit
import Foundation
import SwiftUI
import QalmRenderKit
import Testing
@testable import QalmCore

/// Renders the real command bar views to PNG files for design review, through the render kit
/// (offscreen `NSHostingView`, so the real list and controls draw). Two outputs, each off unless
/// its variable is set; neither asserts anything beyond the kit's own checks:
///   QALM_COMMANDBAR_SNAPSHOTS=<dir> scripts/test.sh --filter CommandBarSnapshotRenders
///     the legacy files `commandbar-<name>.png` (kept until P10)
///   scripts/render.sh --baseline
///     today's command bar as `baseline/commandbar/commandbar-<state>-<variant>.png`
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["QALM_COMMANDBAR_SNAPSHOTS"] != nil
                           || Render.baselineEnabled), .serialized)
struct CommandBarSnapshotRenders {
    var legacyDir: URL? {
        ProcessInfo.processInfo.environment["QALM_COMMANDBAR_SNAPSHOTS"].map { URL(fileURLWithPath: $0) }
    }

    /// Legacy name to baseline state (PRD 10.4 pairs use these states).
    static let states = ["suggestions": "suggestions", "answer-units": "answer", "sections-file-preview": "results-detail",
                         "window-miniscreen": "window-miniscreen", "action-panel": "action-panel",
                         "inline-slider": "inline-slider", "emoji-grid": "emoji"]

    func write(_ name: String, model: CommandBarModel, dark: Bool = false) throws {
        let height = CommandBarLayout.height(model.sections, emojiGrid: model.emojiGridActive, detailOpen: model.detailOpen)
        let size = CGSize(width: CommandBarLayout.width, height: height)
        // The action panel draws its own glass, which renders as nothing offscreen; the offscreen
        // flag gives it an opaque fill (ActionPanel.swift). It also flattens the result list, so
        // it is set only for the action panel; the other states keep the real ScrollView.
        let view = CommandBarView(model: model)
            .environment(\.commandBarOffscreen, model.actionPanel.isOpen)
        let frame = RenderFrame.todayGlass(cornerRadius: CommandBarLayout.cornerRadius)
        if let dir = legacyDir {
            try Render.write(view, to: dir.appendingPathComponent("commandbar-\(name).png"), size: size,
                             variant: dark ? .dark : .light, backdrop: .flat, frame: frame, margin: 20)
        }
        // The baseline renders both appearances from the light call; the "-dark" duplicate is skipped.
        if !dark, let state = Self.states[name] {
            try Render.baseline(view, id: .commandbar, state: state, size: size, frame: frame)
        }
    }

    func model(_ items: [CommandItem], query: String, selection: Int = 0, selecting id: String? = nil,
               suggestions: [CommandItem] = []) -> CommandBarModel {
        let model = CommandBarModel()
        model.query = query
        model.sections = CommandBarController.sections(snapshots: [items], records: [], suggestions: suggestions, now: Date(),
                                                       emojiMode: query.hasPrefix(":"))
        model.selection = id.flatMap { model.indexByID[$0] } ?? selection
        model.targetAppName = "Safari"
        model.targetAppIcon = IconCache.shared.icon(forFile: URL(fileURLWithPath: "/Applications/Safari.app"))
        return model
    }

    static let apps = URL(fileURLWithPath: "/System/Applications")

    func app(_ name: String, score: Double = 0.6, subtitle: String? = nil, accessory: CommandAccessory? = nil) -> CommandItem {
        let url = Self.apps.appendingPathComponent("\(name).app")
        return cmd("launcher.apps:\(name)", score, title: name, subtitle: subtitle, icon: .fileIcon(url),
                   accessory: accessory, preview: .app(url))
    }

    func window(_ key: String, _ title: String, _ keys: [String], ghost: CGRect, score: Double = 0.6) -> CommandItem {
        let spec = MiniScreenSpec(aspect: 1.6, visible: CGRect(x: 0, y: 0.03, width: 1, height: 0.97),
                                  notch: CGRect(x: 0.45, y: 0, width: 0.1, height: 0.03),
                                  windows: [.init(frame: CGRect(x: 0.55, y: 0.12, width: 0.4, height: 0.6)),
                                            .init(frame: CGRect(x: 0.12, y: 0.18, width: 0.52, height: 0.62),
                                                  iconPath: "/Applications/Safari.app", emphasis: .target)],
                                  ghost: ghost, name: "Built-in Retina Display")
        return cmd("windows.commands:\(key)", score, title: title, subtitle: key == "left" ? "Safari — Apple" : nil, icon: .symbol(key == "left" ? "rectangle.lefthalf.filled" : "rectangle.righthalf.filled"),
                   accessory: .shortcut(keys), preview: .miniScreen(spec))
    }

    @Test func suggestions() throws {
        let suggestions = [
            app("Calendar"), app("Notes"),
            cmd("windows.commands:left", 0, title: "Window: left half", icon: .symbol("rectangle.lefthalf.filled"), accessory: .shortcut(["⌃", "⌥", "←"])),
            cmd("control.awake:keep", 0, title: "Keep awake", subtitle: "Until you turn it off", icon: .symbol("cup.and.saucer"), accessory: .toggle(false)),
            cmd("launcher.files:Budget", 0, title: "Budget 2027.numbers", subtitle: "~/Documents", icon: .fileIcon(URL(fileURLWithPath: "/System/Applications/Numbers.app"))),
        ]
        let m = model([], query: "", suggestions: suggestions)
        m.footerKeys = ["Space", "A", "V", "Tab", "D", "←", "→"]
        try write("suggestions", model: m)
        try write("suggestions-dark", model: m, dark: true)
    }

    @Test func answerUnits() throws {
        let items = [
            cmd("launcher.units:km-mi", 0.99, title: "7.456 mi", preview: .answer(kmCard)),
            window("left", "Window: left half", ["⌃", "⌥", "←"], ghost: CGRect(x: 0, y: 0.03, width: 0.5, height: 0.97), score: 0.4),
            window("right", "Window: right half", ["⌃", "⌥", "→"], ghost: CGRect(x: 0.5, y: 0.03, width: 0.5, height: 0.97), score: 0.38),
            cmd("launcher.files:route", 0.35, title: "12 km route.gpx", subtitle: "~/Documents/Rides",
                icon: .fileIcon(URL(fileURLWithPath: "/tmp/route.gpx")), accessory: .text("Yesterday")),
        ]
        let m = model(items, query: "12 km in mi")
        try write("answer-units", model: m)
    }

    @Test func sectionsWithFilePreview() async throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/QalmCore/CommandBar/CommandBarLayout.swift")
        let items = [
            app("Calculator", score: 0.7, subtitle: "Utilities"),
            cmd("launcher.files:layout", 0.69, title: "CommandBarLayout.swift", subtitle: "~/code/qalm",
                icon: .fileIcon(source), accessory: .text("Today"), preview: .file(source)),
            cmd("launcher.files:spec", 0.6, title: "Layout notes.md", subtitle: "~/Documents", icon: .fileIcon(URL(fileURLWithPath: "/tmp/notes.md")),
                accessory: .text("28 Nov"), preview: .file(URL(fileURLWithPath: "/tmp/notes.md"))),
            cmd("launcher.files:grid", 0.55, title: "Grid layout.sketch", subtitle: "~/Design", icon: .fileIcon(URL(fileURLWithPath: "/tmp/g.sketch")),
                accessory: .text("12 Oct"), preview: .file(URL(fileURLWithPath: "/tmp/g.sketch"))),
            cmd("windows.commands:layout", 0.5, title: "Save window layout", subtitle: "3 windows", icon: .symbol("rectangle.3.group"),
                preview: .facts(title: "Save window layout", symbol: "rectangle.3.group", rows: [])),
            cmd("launcher.quicklinks:gh", 0.45, title: "Search GitHub", subtitle: "github.com/search?q=…", icon: .symbol("link"), completion: "gh "),
        ]
        let m = model(items, query: "layout", selecting: "launcher.files:layout")
        m.detailOpen = true
        var facts = await CommandFileFacts.load(source)
        facts.location = "~/code/qalm/Sources/QalmCore/CommandBar"   // no machine paths in committed images
        m.remember(facts, for: source)
        if let head = await CommandFileFacts.head(of: source) { m.remember(head: head, for: source) }
        try write("sections-file-preview", model: m)
    }

    @Test func windowMiniScreen() throws {
        let items = [
            window("left", "Window: left half", ["⌃", "⌥", "←"], ghost: CGRect(x: 0, y: 0.03, width: 0.5, height: 0.97), score: 0.8),
            window("right", "Window: right half", ["⌃", "⌥", "→"], ghost: CGRect(x: 0.5, y: 0.03, width: 0.5, height: 0.97), score: 0.75),
            window("max", "Window: maximise", ["⌃", "⌥", "↩"], ghost: CGRect(x: 0, y: 0.03, width: 1, height: 0.97), score: 0.7),
            window("centre", "Window: centre", ["⌃", "⌥", "C"], ghost: CGRect(x: 0.2, y: 0.18, width: 0.6, height: 0.66), score: 0.65),
        ]
        let m = model(items, query: "window")
        m.detailOpen = true
        try write("window-miniscreen", model: m)
    }

    @Test func actionPanel() throws {
        let file = URL(fileURLWithPath: "/tmp/report.pdf")
        let item = cmd("launcher.files:report", 0.8, title: "Quarterly report.pdf", subtitle: "~/Documents/Work",
                       icon: .fileIcon(file), accessory: .text("Today"), preview: .file(file),
                       secondary: [("Reveal in Finder", { _ in .dismiss }), ("Copy Path", { _ in .dismiss }),
                                   ("Open With Preview", { _ in .dismiss }), ("Move to Trash", { _ in .dismiss })],
                       secondaryInfo: [CommandActionInfo(), CommandActionInfo(shortcut: ["⌘", "⇧", "C"]), CommandActionInfo(),
                                       CommandActionInfo(symbol: "trash", shortcut: ["⌘", "⌫"], role: .destructive)])
        let items = [item,
                     cmd("launcher.files:report-old", 0.6, title: "Quarterly report draft.pages", subtitle: "~/Documents/Work",
                         icon: .fileIcon(URL(fileURLWithPath: "/tmp/r.pages")), accessory: .text("3 Nov")),
                     cmd("launcher.files:report-q2", 0.55, title: "Q2 report.numbers", subtitle: "~/Documents/Work",
                         icon: .fileIcon(URL(fileURLWithPath: "/tmp/r.numbers")), accessory: .text("12 Jul")),
                     app("Preview", score: 0.5),
                     cmd("launcher.scripts:report", 0.45, title: "Make weekly report", subtitle: "Script", icon: .symbol("terminal")),
                     cmd("claude.ask:q", 0, title: "Ask Claude “report”", icon: .symbol("sparkle"), fallback: true)]
        let m = model(items, query: "report", selecting: "launcher.files:report")
        let bar = CommandBarController()
        bar.usage = MemoryUsageStore()
        m.actionPanel.open(bar.actionEntries(for: item, row: 0))
        try write("action-panel", model: m)
    }

    @Test func inlineSlider() throws {
        let control = CommandInlineControl.slider(value: 37.5, range: 0...100, step: 6.25, detents: [0, 50, 100],
                                                  format: { "\(Int($0.rounded()))%" }, set: { _ in })
        let items = [
            cmd("control.audio:volume", 0.97, title: "Volume", subtitle: "MacBook Air Speakers", icon: .symbol("speaker.wave.2"),
                accessory: .level(0.375), control: control),
            cmd("control.audio:mute", 0.7, title: "Mute", icon: .symbol("speaker.slash"), accessory: .toggle(false)),
            cmd("control.audio:output", 0.6, title: "Sound output", subtitle: "MacBook Air Speakers", icon: .symbol("hifispeaker"), completion: "output "),
            cmd("control.audio:input", 0.55, title: "Sound input", subtitle: "MacBook Air Microphone", icon: .symbol("mic"), completion: "input "),
        ]
        let m = model(items, query: "vol")
        m.controlFocused = true
        m.controlValue = 43.75
        m.toast = ActionBarStatus("Volume 44%")
        try write("inline-slider", model: m)
    }

    @Test func emojiGrid() throws {
        let glyphs = ["😀 grinning", "😃 smiley", "😄 smile", "😁 grin", "😆 laughing", "😅 sweat smile", "🤣 rofl", "😂 joy",
                      "🙂 slightly smiling", "🙃 upside down", "😉 wink", "😊 blush", "😇 innocent", "🥰 smiling hearts", "😍 heart eyes", "🤩 star struck",
                      "😘 kissing heart", "😗 kissing", "☺️ relaxed", "😚 kissing closed eyes", "😙 kissing smiling", "🥲 smiling tear", "😋 yum", "😛 tongue",
                      "😜 winking tongue", "🤪 zany", "😝 squinting tongue", "🤑 money mouth", "🤗 hugging", "🤭 hand over mouth", "🫢 open eyes hand", "🤫 shushing"]
        let items = glyphs.enumerated().map { index, entry in
            let parts = entry.split(separator: " ", maxSplits: 1)
            return cmd("launcher.emoji:\(parts[0])", 0.99 - Double(index) * 0.001, title: "\(parts[0])  \(parts[1])", group: .emoji)
        }
        let m = model(items, query: ":smil", selection: 2)
        try write("emoji-grid", model: m)
    }
}
