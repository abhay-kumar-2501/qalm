import AppKit
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmAutopilotUI

@MainActor @Suite struct UIFeatureTests {
    @Test func declaresTheTaskPanelHotkeyOnControlOptionP() {
        let h = UIHarness()
        _ = AutopilotUIFeature(context: h.context)
        let descriptor = h.hotkeys.descriptors.first { $0.id == "autopilot.panel" }
        #expect(descriptor?.defaultCombo == KeyCombo(keyCode: 35, modifiers: [.control, .option]))
        #expect(descriptor?.feature == .autopilot && AutopilotUIFeature.id == .autopilot)
    }

    @Test func offersTheCommandRowAMenuItemAndASettingsPane() {
        let h = UIHarness()
        let feature = AutopilotUIFeature(context: h.context)
        #expect(feature.commandProviders.count == 1 && feature.commandProviders[0].id == "autopilot.run")
        #expect(feature.menuItems().map(\.title) == ["Autopilot Tasks"])
        #expect(feature.makeSettingsView() != nil)
    }

    @Test func idleMeansOneSubscriptionNoActivityAndNoWindow() {
        let h = UIHarness()
        let feature = AutopilotUIFeature(context: h.context)
        feature.headlessPanels = true
        feature.start()
        #expect(h.engine.observerCount == 1 && h.activities.posted.isEmpty && h.keystrokes.posted == 0)
        feature.stop()
        #expect(h.activities.current.isEmpty)
    }

    @Test func theFirstTaskShowsWhatLeavesTheMacAndNothingIsSubmittedUntilContinue() {
        let h = UIHarness()
        let feature = AutopilotUIFeature(context: h.context)
        feature.headlessPanels = true
        feature.start()
        feature.run(instruction: "move my screenshots into folders", targetApp: nil)
        #expect(h.engine.calls.isEmpty)
        h.settings.set(AutopilotSettingKeys.firstRunAcknowledged, true)
        feature.run(instruction: "move my screenshots into folders", targetApp: nil)
        #expect(h.engine.calls == [.submit("move my screenshots into folders")])
        feature.stop()
    }

    @Test func aSubmittedTaskTellsTheToolsWhichAppWasInFront() async {
        let h = UIHarness()
        h.settings.set(AutopilotSettingKeys.firstRunAcknowledged, true)
        let feature = AutopilotUIFeature(context: h.context)
        feature.headlessPanels = true
        feature.start()
        final class Box: @unchecked Sendable { var info: [AnyHashable: Any]? }
        let box = Box()
        let observer = NotificationCenter.default.addObserver(forName: AutopilotUIFeature.originNotification, object: nil, queue: nil) { box.info = $0.userInfo }
        defer { NotificationCenter.default.removeObserver(observer) }
        feature.run(instruction: "open my standup setup now", targetApp: NSRunningApplication.current)
        #expect(box.info == nil)        // qalm itself is never "the app in front"
        let other = NSWorkspace.shared.runningApplications.first { $0.processIdentifier != NSRunningApplication.current.processIdentifier && $0.bundleIdentifier != nil }
        if let other {
            feature.run(instruction: "open my standup setup now", targetApp: other)
            #expect(box.info?["pid"] as? Int == Int(other.processIdentifier) && box.info?["bundleID"] as? String == other.bundleIdentifier)
        }
        feature.stop()
    }

    @Test func theNotificationNameMatchesTheOneTheToolsListenFor() {
        // QalmAutopilotTools cannot be imported here (targets share only Core); its constant is
        // "dev.qalm.autopilot.taskOrigin" and the tools tests pin it from their side.
        #expect(AutopilotUIFeature.originNotification.rawValue == "dev.qalm.autopilot.taskOrigin")
    }

    @Test func snapshotsReachTheIslandAndStopClearsIt() {
        let h = UIHarness()
        let feature = AutopilotUIFeature(context: h.context)
        feature.headlessPanels = true
        feature.start()
        let id = TaskID()
        h.engine.tasks = [Snap.task(.running, id: id, plan: Snap.simplePlan, step: 2)]
        #expect(h.activities.activity("autopilot.running") != nil)
        feature.stop()
        #expect(h.activities.activity("autopilot.running") == nil)
        h.engine.tasks = [Snap.task(.running, id: id, plan: Snap.simplePlan, step: 3)]
        #expect(h.activities.activity("autopilot.running") == nil)      // stopped features ignore the engine
    }

    @Test func aRequestIsPostedAndAnsweredThroughTheEngine() {
        let h = UIHarness()
        let feature = AutopilotUIFeature(context: h.context)
        feature.headlessPanels = true
        feature.start()
        let id = TaskID()
        let request = AutopilotPendingRequest(reason: .confirmation, prompt: "Trash a.txt?", details: ["~/Desktop/a.txt"])
        h.engine.tasks = [Snap.task(.awaitingUser(.confirmation), id: id, plan: Snap.simplePlan, step: 1, pending: request)]
        let post = h.activities.activity("autopilot.needsYou")
        #expect(post?.rows.map(\.value) == ["~/Desktop/a.txt"])
        post?.actions.first { $0.id == "primary" }?.run()
        post?.actions.first { $0.id == "secondary" }?.run()
        #expect(h.engine.calls == [.answer(.approve, id), .answer(.decline, id)])
        feature.stop()
    }

    @Test func theSkipPlanCardSettingStartsAnEasyPlanByItself() {
        let h = UIHarness()
        h.settings.set(AutopilotSettingKeys.skipPlanCard, true)
        let feature = AutopilotUIFeature(context: h.context)
        feature.headlessPanels = true
        feature.start()
        let id = TaskID()
        h.engine.tasks = [Snap.task(.awaitingStart, id: id, plan: Snap.simplePlan)]
        #expect(h.engine.calls == [.approve(id)])
        feature.stop()
    }

    @Test func aReplacedEngineIsPickedUp() {
        let h = UIHarness()
        let feature = AutopilotUIFeature(context: h.context)
        feature.headlessPanels = true
        feature.start()
        let second = FakeAutopilot()
        h.context.autopilot = second
        h.settings.set(AutopilotSettingKeys.firstRunAcknowledged, true)
        feature.run(instruction: "make a list of my files", targetApp: nil)
        #expect(second.calls == [.submit("make a list of my files")] && h.engine.calls.isEmpty)
        feature.stop()
    }
}

// MARK: Views

@MainActor @Suite struct ViewSmokeTests {
    private func size<V: View>(_ view: V, rendering: HUDRendering = .standard, width: CGFloat = 520) -> NSSize {
        let host = NSHostingView(rootView: view.environment(\.hudRendering, rendering).frame(width: width))
        host.frame = NSRect(x: 0, y: 0, width: width, height: 800)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    private static let highContrast = HUDRendering(accessibility: HUDAccessibility(reduceMotion: true, increaseContrast: true,
                                                                                    reduceTransparency: true, differentiateWithoutColor: true))

    @Test func planCardRendersWithAndWithoutAPlanInEveryAccessibilityMode() {
        let task = Snap.task(.awaitingStart, plan: Snap.plan([Snap.step(1, "Find files", app: "com.apple.finder"),
                                                              Snap.step(2, "Trash the old ones", tier: .accessibility, effect: .destructive, asks: true)],
                                                             maxEffect: .destructive))
        for mode in [HUDRendering.standard, Self.highContrast] {
            var draft = task.instruction
            let view = PlanCardView(task: task, draft: Binding(get: { draft }, set: { draft = $0 }), onStart: {}, onRevise: { _ in }, onDiscard: {})
            #expect(size(view, rendering: mode).height > 150)
        }
        var draft = ""
        let planning = PlanCardView(task: Snap.task(.planning), draft: Binding(get: { draft }, set: { draft = $0 }), onStart: {}, onRevise: { _ in }, onDiscard: {})
        #expect(size(planning).height > 50)
    }

    @Test func everyKindOfRequestRenders() {
        for reason in AutopilotWaitReason.allCases {
            let request = AutopilotPendingRequest(reason: reason, prompt: "Send the draft to the address on the page?",
                                                  details: ["To: a@b.co", "Subject: Hi"], choices: reason == .question ? ["One", "Two"] : [],
                                                  tainted: true, flaggedProvenance: ["a@b.co"])
            let view = PendingRequestView(task: Snap.task(.awaitingUser(reason), pending: request), request: request, onResponse: { _ in }, onAnswer: { _ in })
            #expect(size(view).height > 100, "\(reason)")
            #expect(size(view, rendering: Self.highContrast).height > 100, "\(reason)")
        }
    }

    @Test func aRequestWithAScreenshotRenders() throws {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 400, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let jpeg = try #require(rep.representation(using: .jpeg, properties: [:]))
        let request = AutopilotPendingRequest(reason: .confirmation, prompt: "Press Send?", screenshot: jpeg)
        let view = PendingRequestView(task: Snap.task(.awaitingUser(.confirmation), pending: request), request: request, onResponse: { _ in }, onAnswer: { _ in })
        #expect(size(view).height > 200)
    }

    @Test func theTaskPanelRendersListAndDetailForEveryState() {
        let waiting = Snap.task(.awaitingUser(.confirmation), plan: Snap.simplePlan, step: 2,
                                pending: AutopilotPendingRequest(reason: .confirmation, prompt: "Trash?", details: ["a"]))
        let tasks = [Snap.task(.running, plan: Snap.simplePlan, step: 1), waiting, Snap.task(.queued), Snap.task(.awaitingStart, plan: Snap.simplePlan),
                     Snap.task(.done(.succeeded), canUndo: true, summary: "Done", links: ["/tmp/a"]), Snap.task(.done(.failed), summary: "No")]
        let engine = FakeAutopilot()
        engine.tasks = tasks
        let model = TaskPanelModel(control: engine, location: TaskLogLocation(baseDirectory: makeTempDirectory()))
        for task in tasks {
            model.select(task.id)
            #expect(size(TaskPanelView(model: model, onExport: { _ in }, onClose: {}), width: 820).height > 200)
        }
        engine.tasks = []
        model.apply([])
        #expect(size(TaskPanelView(model: model, onExport: { _ in }, onClose: {}), width: 820).height > 100)
    }

    @Test func theSettingsPaneRenders() {
        let h = UIHarness()
        let view = AutopilotSettingsView(model: AutopilotSettingsModel(settings: h.settings), requestContacts: {},
                                         confirmLiftingDeny: { _ in false }, chooseFolder: { nil }, chooseApp: { nil }, revealLogs: {})
        #expect(size(view, width: 640).height > 300)
    }
}

// MARK: Rules of the house

@Suite struct HouseRuleTests {
    private static var sources: [(name: String, text: String)] {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/QalmAutopilotUI")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return files.filter { $0.hasSuffix(".swift") }.compactMap { name in
            (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)).map { (name, $0) }
        }
    }

    @Test func noColourFontSizeOrDurationIsHardCoded() {
        let forbidden = ["Color(red", "Color(hex", "Color(white", "Color(.", "Color.red", "Color.blue", "Color.green", "Color.orange", "Color.yellow",
                         ".foregroundStyle(.red", ".foregroundStyle(.blue", ".foregroundStyle(.green", ".foregroundStyle(.orange",
                         ".foregroundColor(", "NSColor(", ".system(size", "Font.custom", ".easeIn", ".easeOut", ".easeInOut", ".linear(", ".spring(",
                         "duration:", "withAnimation(.", ".animation(."]
        let allowed: [String: Set<String>] = [:]
        for (name, text) in Self.sources {
            for line in text.split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") && !line.trimmingCharacters(in: .whitespaces).hasPrefix("///") {
                for pattern in forbidden where line.contains(pattern) && !(allowed[name]?.contains(pattern) ?? false) {
                    Issue.record("\(name): hard-coded visual value `\(pattern)` in: \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
    }

    @Test func noTargetCodePostsInputOrTakesFocus() {
        let forbidden = ["CGEvent", "NSEvent.addGlobalMonitor", "addGlobalMonitorForEvents", "NSApp.activate", ".activate(", "makeKeyAndOrderFront", "NSAppleScript",
                         "AXUIElement", "removeItem("]
        for (name, text) in Self.sources {
            for line in text.split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") && !line.trimmingCharacters(in: .whitespaces).hasPrefix("///") {
                for pattern in forbidden where line.contains(pattern) {
                    // The user-initiated task panel (⌃⌥P, the menu item, Open on the Island) may become key.
                    if pattern == "makeKeyAndOrderFront", name == "AutopilotPanels.swift" { continue }
                    Issue.record("\(name): `\(pattern)` in: \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
    }

    @Test func quietPanelsAreNeverMadeKey() {
        let panels = Self.sources.first { $0.name == "AutopilotPanels.swift" }?.text ?? ""
        let quiet = panels.components(separatedBy: "func showPlanCard").last?.components(separatedBy: "// MARK: First run").first ?? ""
        #expect(quiet.contains("orderFrontRegardless") && !quiet.contains("makeKey") && !quiet.contains(".show("))
    }
}
