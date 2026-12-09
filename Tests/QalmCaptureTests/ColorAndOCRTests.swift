import AppKit
import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmCapture

@Suite struct ColorFormatTests {
    let color = RGBColor(hex: "#336699")!

    @Test func hexRoundTrips() {
        #expect(ColorFormat.hex.string(for: color) == "#336699")
        #expect(RGBColor(hex: "336699") == color)
        #expect(RGBColor(hex: "#33669") == nil)
        #expect(RGBColor(hex: "#GG6699") == nil)
    }

    @Test func rgbHslAndSwiftUI() {
        #expect(ColorFormat.rgb.string(for: color) == "rgb(51, 102, 153)")
        #expect(ColorFormat.hsl.string(for: color) == "hsl(210, 50%, 40%)")
        #expect(ColorFormat.swiftUI.string(for: color) == "Color(red: 0.200, green: 0.400, blue: 0.600)")
    }

    @Test func hslOfGreysAndPrimaries() {
        #expect(ColorFormat.hsl.string(for: RGBColor(hex: "#808080")!) == "hsl(0, 0%, 50%)")
        #expect(ColorFormat.hsl.string(for: RGBColor(hex: "#FF0000")!) == "hsl(0, 100%, 50%)")
        #expect(ColorFormat.hsl.string(for: RGBColor(hex: "#00FF00")!) == "hsl(120, 100%, 50%)")
        #expect(ColorFormat.hsl.string(for: RGBColor(hex: "#0000FF")!) == "hsl(240, 100%, 50%)")
        #expect(ColorFormat.hsl.string(for: RGBColor(hex: "#FFFFFF")!) == "hsl(0, 0%, 100%)")
    }

    @Test func displayP3IsAConversionNotACopy() {
        let p3 = color.displayP3
        for component in [p3.r, p3.g, p3.b] { #expect((0...1).contains(component)) }
        // sRGB #336699 is a little less saturated in the wider P3 space.
        #expect(abs(p3.r - 0.2) > 0.005 || abs(p3.b - 0.6) > 0.005)
        #expect(ColorFormat.displayP3.string(for: color).hasPrefix("Color(.displayP3, red: "))
        // White stays white.
        let white = RGBColor(hex: "#FFFFFF")!.displayP3
        #expect(abs(white.r - 1) < 0.01 && abs(white.g - 1) < 0.01 && abs(white.b - 1) < 0.01)
    }

    @Test func recentColoursKeepTwelveNewestFirstWithoutRepeats() {
        var list: [String] = []
        for i in 0..<15 { list = RecentColors.adding(String(format: "#%06X", i), to: list) }
        #expect(list.count == 12)
        #expect(list.first == "#00000E")
        list = RecentColors.adding("#000005", to: list)
        #expect(list.first == "#000005")
        #expect(list.filter { $0 == "#000005" }.count == 1)
        #expect(list.count == 12)
        #expect(RecentColors.adding("#abcdef", to: []) == ["#ABCDEF"])
    }
}

@MainActor @Suite struct ColorPickerServiceTests {
    @Test func aPickCopiesTheHexAndRemembersIt() {
        let rig = Rig()
        defer { rig.tearDown() }
        let sampler = FakeSampler()
        sampler.next = NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1)
        let service = ColorPickerService(context: rig.context, sampler: sampler, pasteboard: rig.pasteboard)
        var copied: String?
        service.pick { copied = $0 }
        #expect(copied == "#336699")
        #expect(rig.pasteboard.string(forType: .string) == "#336699")
        #expect(rig.pasteboardGuard.isOwnWrite(changeCount: rig.pasteboard.changeCount))
        #expect(service.recent == ["#336699"])
    }

    @Test func aPickIsReportedAsANoticeWithTheIslandOff() {
        let rig = Rig()
        defer { rig.tearDown() }
        let sampler = FakeSampler()
        sampler.next = NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1)
        ColorPickerService(context: rig.context, sampler: sampler, pasteboard: rig.pasteboard).pick()
        let notice = rig.notices.shown.first { $0.id.hasPrefix("capture.color.") }
        #expect(notice?.title == "Color copied")
        #expect(notice?.message == "#336699")
    }

    @Test func aCancelledPickReportsNothing() {
        let rig = Rig()
        defer { rig.tearDown() }
        ColorPickerService(context: rig.context, sampler: FakeSampler(), pasteboard: rig.pasteboard).pick()
        #expect(rig.notices.shown.isEmpty)
    }

    @Test func otherFormatsAreCopiedOnRequest() {
        let rig = Rig()
        defer { rig.tearDown() }
        let sampler = FakeSampler()
        sampler.next = NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1)
        let service = ColorPickerService(context: rig.context, sampler: sampler, pasteboard: rig.pasteboard)
        service.pick(format: .rgb)
        #expect(rig.pasteboard.string(forType: .string) == "rgb(51, 102, 153)")
        #expect(service.recent == ["#336699"])             // always remembered as hex
    }

    @Test func cancellingTheLoupeCopiesNothing() {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.pasteboard.setString("keep me", forType: .string)
        let sampler = FakeSampler()
        let service = ColorPickerService(context: rig.context, sampler: sampler, pasteboard: rig.pasteboard)
        var called = false
        var result: String? = "x"
        service.pick { called = true; result = $0 }
        #expect(called)
        #expect(result == nil)
        #expect(rig.pasteboard.string(forType: .string) == "keep me")
        #expect(service.recent.isEmpty)
    }

    @Test func copyingARecentColourDoesNotReorderTheList() {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.settings.set(RecentColors.key, ["#111111", "#222222"])
        let service = ColorPickerService(context: rig.context, sampler: FakeSampler(), pasteboard: rig.pasteboard)
        #expect(service.copy(hex: "#222222", format: .rgb) == "rgb(34, 34, 34)")
        #expect(service.recent == ["#111111", "#222222"])
        #expect(service.copy(hex: "nonsense", format: .hex) == nil)
    }
}

@Suite struct OCRGeometryTests {
    @Test func rectFromAnyDragDirection() {
        #expect(OCRGeometry.rect(from: CGPoint(x: 50, y: 40), to: CGPoint(x: 10, y: 90)) == CGRect(x: 10, y: 40, width: 40, height: 50))
    }

    @Test func cropScalesPointsToPixelsOnARetinaDisplay() {
        // A 1470 x 956 pt view over a 2940 x 1912 px image.
        let crop = OCRGeometry.cropRect(selection: CGRect(x: 100, y: 200, width: 300, height: 50),
                                        viewSize: CGSize(width: 1470, height: 956), imageSize: CGSize(width: 2940, height: 1912))
        #expect(crop == CGRect(x: 200, y: 400, width: 600, height: 100))
    }

    @Test func cropIsClampedToTheImage() {
        let crop = OCRGeometry.cropRect(selection: CGRect(x: 900, y: 500, width: 300, height: 300),
                                        viewSize: CGSize(width: 1000, height: 600), imageSize: CGSize(width: 2000, height: 1200))
        #expect(crop == CGRect(x: 1800, y: 1000, width: 200, height: 200))
    }

    @Test func tinyOrOffScreenSelectionsAreNotSelections() {
        let view = CGSize(width: 1000, height: 600), image = CGSize(width: 2000, height: 1200)
        #expect(OCRGeometry.cropRect(selection: CGRect(x: 10, y: 10, width: 3, height: 200), viewSize: view, imageSize: image) == nil)
        #expect(OCRGeometry.cropRect(selection: CGRect(x: 2000, y: 10, width: 100, height: 100), viewSize: view, imageSize: image) == nil)
        #expect(OCRGeometry.cropRect(selection: CGRect(x: 10, y: 10, width: 100, height: 100), viewSize: .zero, imageSize: image) == nil)
    }
}

@Suite struct OCRTextTests {
    private func line(_ text: String, x: Double, y: Double, w: Double = 0.2, h: Double = 0.05) -> OCRText.Line {
        OCRText.Line(text: text, box: CGRect(x: x, y: y, width: w, height: h))
    }

    @Test func readsTopToBottomLeftToRight() {
        let joined = OCRText.join([line("second", x: 0.1, y: 0.5), line("first", x: 0.1, y: 0.8), line("third", x: 0.1, y: 0.2)])
        #expect(joined == "first\nsecond\nthird")
    }

    @Test func boxesOnTheSameRowJoinWithASpace() {
        let joined = OCRText.join([line("world", x: 0.4, y: 0.80), line("Hello", x: 0.1, y: 0.805)])
        #expect(joined == "Hello world")
    }

    @Test func blankLinesAreDropped() {
        #expect(OCRText.join([line("  ", x: 0, y: 0.5), line("x", x: 0, y: 0.1)]) == "x")
        #expect(OCRText.join([]) == "")
    }

    @Test func activityTitleMatchesTheSpecWording() {
        #expect(OCRText.activityTitle(characters: 214) == "Text copied, 214 characters")
    }
}

@MainActor @Suite struct OCRServiceTests {
    private func service(_ rig: Rig, grabber: FakeGrabber, selector: FakeSelector, recognizer: FakeRecognizer) -> OCRService {
        OCRService(context: rig.context, grabber: grabber, selector: selector, recognizer: recognizer, pasteboard: rig.pasteboard)
    }

    private func readyRig() -> (Rig, FakeGrabber, FakeSelector, FakeRecognizer) {
        let rig = Rig()
        rig.permissions.statuses[.screenRecording] = .granted
        let grabber = FakeGrabber()
        grabber.image = makeImage(width: 2000, height: 1200)
        let selector = FakeSelector()
        selector.result = (CGRect(x: 100, y: 100, width: 400, height: 200), CGSize(width: 1000, height: 600))
        return (rig, grabber, selector, FakeRecognizer())
    }

    @Test func withoutScreenRecordingItExplainsAndDoesNothing() async {
        let rig = Rig()
        defer { rig.tearDown() }
        let grabber = FakeGrabber(), selector = FakeSelector(), recognizer = FakeRecognizer()
        rig.pasteboard.setString("untouched", forType: .string)
        let result = await service(rig, grabber: grabber, selector: selector, recognizer: recognizer).run()
        #expect(result == .notPermitted)
        #expect(grabber.captures == 0)                      // nothing was captured
        #expect(recognizer.imagesRead == 0)
        #expect(rig.pasteboard.string(forType: .string) == "untouched")
        #expect(rig.notices.shown.first?.message.contains("Screen Recording") == true)
        #expect(rig.notices.shown.first?.message == "Allow Screen Recording for qalm in System Settings, then try again. Nothing was captured.")
    }

    @Test func theFixItAsksMacOSFirstSoQalmAppearsInTheList() async {
        // Opening the Screen Recording pane alone shows a list without qalm; `request` makes macOS
        // add it (and opens Settings itself when no prompt can be shown).
        let permissions = RecordingPermissions()
        let rig = Rig()
        defer { rig.tearDown() }
        let context = AppContext(hotkeys: rig.hotkeys, settings: rig.settings, secrets: FakeSecrets(), permissions: permissions,
                                 commandBar: rig.commandBar, confirm: FakeConfirmer(), keystrokes: rig.keystrokes,
                                 pasteboardGuard: rig.pasteboardGuard, fileSearch: FakeFileSearch(), power: FakePower(),
                                 log: Log(), activities: rig.activities, notices: rig.notices, settingsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("qalm-test-\(UUID().uuidString)", isDirectory: true))
        let result = await OCRService(context: context, grabber: FakeGrabber(), selector: FakeSelector(),
                                      recognizer: FakeRecognizer(), pasteboard: rig.pasteboard).run()
        #expect(result == .notPermitted)
        rig.notices.click("open", in: "capture.ocr.permission")
        #expect(permissions.requested == [.screenRecording])
        #expect(permissions.openedSettings.isEmpty)        // not by us: the center does it when needed
    }

    @Test func recognisedTextGoesToThePasteboardAndPostsAnActivity() async {
        let (rig, grabber, selector, recognizer) = readyRig()
        defer { rig.tearDown() }
        recognizer.lines = [OCRText.Line(text: "Hello world", box: CGRect(x: 0.1, y: 0.5, width: 0.3, height: 0.05))]
        let result = await service(rig, grabber: grabber, selector: selector, recognizer: recognizer).run()
        #expect(result == .copied(characters: 11))
        #expect(rig.pasteboard.string(forType: .string) == "Hello world")
        #expect(rig.pasteboardGuard.isOwnWrite(changeCount: rig.pasteboard.changeCount))
        // The crop handed to Vision is the selection scaled to pixels: 800 x 400.
        #expect(recognizer.lastSize == CGSize(width: 800, height: 400))
        let activity = rig.activities.current.first { $0.id == "capture.ocr" }
        // With no Island listening the bus keeps nothing; with one it would show this title.
        #expect(activity == nil || activity?.title == "Text copied, 11 characters")
    }

    @Test func theActivityIsPostedWithTheResultTitle() async {
        let (rig, grabber, selector, recognizer) = readyRig()
        defer { rig.tearDown() }
        recognizer.lines = [OCRText.Line(text: String(repeating: "x", count: 214), box: CGRect(x: 0, y: 0.5, width: 0.3, height: 0.05))]
        let token = rig.activities.observe { _ in }          // an Island is listening
        defer { token.cancel() }
        _ = await service(rig, grabber: grabber, selector: selector, recognizer: recognizer).run()
        let activity = rig.activities.current.first { $0.id == "capture.ocr" }
        #expect(activity?.title == "Text copied, 214 characters")
        #expect(activity?.kind == .capture)
    }

    @Test func cancellingLeavesThePasteboardAndReadsNothing() async {
        let (rig, grabber, selector, recognizer) = readyRig()
        defer { rig.tearDown() }
        selector.result = nil
        rig.pasteboard.setString("untouched", forType: .string)
        let result = await service(rig, grabber: grabber, selector: selector, recognizer: recognizer).run()
        #expect(result == .cancelled)
        #expect(recognizer.imagesRead == 0)
        #expect(rig.pasteboard.string(forType: .string) == "untouched")
    }

    @Test func noTextFoundKeepsTheClipboard() async {
        let (rig, grabber, selector, recognizer) = readyRig()
        defer { rig.tearDown() }
        rig.pasteboard.setString("untouched", forType: .string)
        let result = await service(rig, grabber: grabber, selector: selector, recognizer: recognizer).run()
        #expect(result == .noText)
        #expect(rig.pasteboard.string(forType: .string) == "untouched")
    }

    @Test func noTextIsNeverReportedAsCopiedWithTheIslandOff() async {
        let (rig, grabber, selector, recognizer) = readyRig()
        defer { rig.tearDown() }
        _ = await service(rig, grabber: grabber, selector: selector, recognizer: recognizer).run()
        // Nothing observes the activity bus, so the result must reach the user as a notice.
        let notice = rig.notices.shown.first { $0.id.hasPrefix("capture.ocr.") }
        #expect(notice?.title == "No text found")
        #expect(notice?.message == "Nothing was copied.")
        #expect(notice?.message.contains("Copied") == false)
    }

    @Test func noTextIsNeverReportedAsCopiedOnTheIsland() async {
        let (rig, grabber, selector, recognizer) = readyRig()
        defer { rig.tearDown() }
        let token = rig.activities.observe { _ in }
        defer { token.cancel() }
        _ = await service(rig, grabber: grabber, selector: selector, recognizer: recognizer).run()
        let activity = rig.activities.current.first { $0.id == "capture.ocr" }
        #expect(activity?.title == "No text found")
        #expect(activity?.subtitle?.contains("Copied") == false)
        #expect(rig.notices.shown.isEmpty)
    }

    @Test func copiedTextIsReportedAsANoticeWithTheIslandOff() async {
        let (rig, grabber, selector, recognizer) = readyRig()
        defer { rig.tearDown() }
        recognizer.lines = [OCRText.Line(text: "Hello world", box: CGRect(x: 0.1, y: 0.5, width: 0.3, height: 0.05))]
        _ = await service(rig, grabber: grabber, selector: selector, recognizer: recognizer).run()
        let notice = rig.notices.shown.first { $0.id.hasPrefix("capture.ocr.") }
        #expect(notice?.title == "Text copied, 11 characters")
        #expect(notice?.message == "Copied to the clipboard.")
    }

    @Test func eachResultHasItsOwnNoticeSoAnOldTimerCannotDismissANewOne() async {
        let (rig, grabber, selector, recognizer) = readyRig()
        defer { rig.tearDown() }
        let ocr = service(rig, grabber: grabber, selector: selector, recognizer: recognizer)
        _ = await ocr.run()
        _ = await ocr.run()
        let ids = rig.notices.shown.map(\.id).filter { $0.hasPrefix("capture.ocr.") }
        #expect(ids.count == 2)
        #expect(Set(ids).count == 2)                         // distinct ids
        #expect(rig.notices.dismissed.contains(ids[0]))      // the first is replaced by the second
        #expect(!rig.notices.dismissed.contains(ids[1]))
    }

    @Test func aCaptureFailureIsReported() async {
        let (rig, grabber, selector, recognizer) = readyRig()
        defer { rig.tearDown() }
        grabber.image = nil
        let result = await service(rig, grabber: grabber, selector: selector, recognizer: recognizer).run()
        if case .failed = result {} else { Issue.record("expected a failure, got \(result)") }
        #expect(rig.notices.shown.contains { $0.id == "capture.ocr.failed" })
    }

    /// The real Vision engine on a rendered line of text. Needs the on-device models, so it is
    /// skipped on CI runners.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil, "needs the on-device Vision models"))
    func visionReadsRenderedText() async throws {
        let width = 900, height = 160
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 64), .foregroundColor: NSColor.black]
            NSAttributedString(string: "Hello qalm 2026", attributes: attributes).draw(at: NSPoint(x: 24, y: 48))
            return true
        }
        let cg = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let lines = await VisionTextRecognizer().recognize(cg)
        #expect(OCRText.join(lines).lowercased().contains("hello"))
    }
}

/// A permission center that records what was asked.
@MainActor final class RecordingPermissions: PermissionChecking {
    private(set) var requested: [Permission] = []
    private(set) var openedSettings: [Permission] = []
    func status(_ permission: Permission) -> PermissionStatus { .denied }
    func request(_ permission: Permission) { requested.append(permission) }
    func openSystemSettings(for permission: Permission) { openedSettings.append(permission) }
    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken { ObservationToken {} }
}

/// True when a display is attached; the overlay tests need a real screen to put a window on.
private let hasDisplay: Bool = {
    var count: UInt32 = 0
    return CGGetActiveDisplayList(0, nil, &count) == .success && count > 0
}()

/// Serialized: these tests post app-wide notifications (screen change, space change, resign key) that every live
/// overlay observes, so running them side by side cancelled another test's overlay.
@MainActor @Suite(.serialized, .enabled(if: hasDisplay, "needs a display")) struct OCROverlayTests {
    private func makeImage() -> CGImage {
        let context = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }

    /// Starts the overlay and waits until its window is up. Nil when there is no screen (headless).
    private func start(_ overlay: OCROverlay) async -> Task<(selection: CGRect, viewSize: CGSize)?, Never>? {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { return nil }
        let captured = CapturedScreen(image: makeImage(), screen: screen)
        let task = Task { @MainActor in await overlay.select(in: captured) }
        // The panel appears as soon as the task first runs; yielding lets it, with no clock involved.
        for _ in 0..<10_000 where overlay.panel == nil { await Task.yield() }
        if overlay.panel == nil { Issue.record("the overlay never put its window up") }
        return task
    }

    typealias Selection = (selection: CGRect, viewSize: CGSize)?

    /// Awaits the overlay task with a hard bound: a race between the task finishing and a watchdog. Whichever
    /// comes first resumes the continuation exactly once. On timeout the overlay is cancelled and the (possibly
    /// still pending) task is abandoned, so this can never hang the runner; the test then fails on `timedOut`.
    private func result(of task: Task<Selection, Never>, from overlay: OCROverlay,
                        timeout: Duration = .seconds(5)) async -> (timedOut: Bool, value: Selection) {
        await withCheckedContinuation { (continuation: CheckedContinuation<(timedOut: Bool, value: Selection), Never>) in
            let once = ResumeOnce(continuation)
            Task { @MainActor in once.resume((false, await task.value)) }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                overlay.cancel()
                once.resume((true, nil))
            }
        }
    }

    @Test func theFrameSitsBelowTheMenuBarSoTheNotchStaysClear() {
        guard let screen = NSScreen.main else { Issue.record("no screen"); return }
        let panel = OCRSelectionPanel(screen: screen)
        #expect(panel.level.rawValue < Int(CGWindowLevelForKey(.mainMenuWindow)))
    }

    @Test func theHintStaysBelowTheNotch() {
        #expect(OCRGeometry.hintTop(topInset: 0) >= 24)
        #expect(OCRGeometry.hintTop(topInset: 38) > 38)
        let view = OCRSelectionView(image: makeImage(), frame: NSRect(x: 0, y: 0, width: 800, height: 600), topInset: 38)
        view.layout()
        #expect(view.hintFrame.minY >= 38)
    }

    @Test func escAndCommandWBothCancel() {
        #expect(OCRSelectionView.isCancelKey(keyCode: 53, characters: nil, modifiers: []))
        #expect(OCRSelectionView.isCancelKey(keyCode: 13, characters: "w", modifiers: .command))
        #expect(OCRSelectionView.isCancelKey(keyCode: 13, characters: "w", modifiers: [.command, .capsLock]))
        #expect(!OCRSelectionView.isCancelKey(keyCode: 13, characters: "w", modifiers: []))
        #expect(!OCRSelectionView.isCancelKey(keyCode: 13, characters: "w", modifiers: [.command, .shift]))
        #expect(!OCRSelectionView.isCancelKey(keyCode: 0, characters: "a", modifiers: .command))
        let view = OCRSelectionView(image: makeImage(), frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        var cancelled = false
        view.onFinish = { rect, _ in cancelled = rect == nil }
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
                                     context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13)
        #expect(event.map(view.performKeyEquivalent(with:)) == true)
        #expect(cancelled)
    }

    @Test func theFrameCancelsWhenItLosesKey() async {
        let overlay = OCROverlay()
        guard let task = await start(overlay), let panel = overlay.panel else { return }
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
        let outcome = await result(of: task, from: overlay)
        #expect(!outcome.timedOut)
        #expect(outcome.value == nil)
        #expect(overlay.panel == nil)                      // the window is gone, not stuck
    }

    @Test func theFrameCancelsWhenTheDisplaysChange() async {
        let overlay = OCROverlay()
        guard let task = await start(overlay) else { return }
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let outcome = await result(of: task, from: overlay)
        #expect(!outcome.timedOut)
        #expect(outcome.value == nil)
        #expect(overlay.panel == nil)
    }

    @Test func theFrameCancelsWhenTheSpaceChanges() async {
        let overlay = OCROverlay()
        guard let task = await start(overlay) else { return }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
        let outcome = await result(of: task, from: overlay)
        #expect(!outcome.timedOut)
        #expect(outcome.value == nil)
        #expect(overlay.panel == nil)
    }

    @Test func anotherWindowLosingKeyDoesNotCancel() async {
        let overlay = OCROverlay()
        guard let task = await start(overlay) else { return }
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: NSWindow())
        #expect(overlay.panel != nil)
        overlay.cancel()
        let outcome = await result(of: task, from: overlay)
        #expect(!outcome.timedOut)
        #expect(outcome.value == nil)
    }
}

/// Resumes a continuation at most once; later calls are ignored.
@MainActor private final class ResumeOnce {
    private var continuation: CheckedContinuation<(timedOut: Bool, value: (selection: CGRect, viewSize: CGSize)?), Never>?
    init(_ continuation: CheckedContinuation<(timedOut: Bool, value: (selection: CGRect, viewSize: CGSize)?), Never>) {
        self.continuation = continuation
    }
    func resume(_ result: (timedOut: Bool, value: (selection: CGRect, viewSize: CGSize)?)) {
        continuation?.resume(returning: result)
        continuation = nil
    }
}
