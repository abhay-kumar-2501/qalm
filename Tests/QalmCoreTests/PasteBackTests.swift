import AppKit
import Foundation
import Testing
@testable import QalmCore

/// Records posted keystrokes and what the clipboard held at that moment.
@MainActor private final class PasteKeystrokes: KeystrokePosting {
    var posted: [SyntheticKeystroke] = []
    var clipboardAtPost: [String?] = []
    var error: (any Error)?
    let pasteboard: NSPasteboard
    init(pasteboard: NSPasteboard) { self.pasteboard = pasteboard }
    func post(_ keystroke: SyntheticKeystroke) throws {
        if let error { throw error }
        posted.append(keystroke)
        clipboardAtPost.append(pasteboard.string(forType: .string))
    }
}

/// A frontmost app that comes forward on `activate` (or never, when `stuck`).
@MainActor private final class Front: FrontmostAppWatching {
    var frontmostPID: pid_t?
    var stuck = false
    var activated: [pid_t] = []
    var waitedFor: [pid_t?] = []
    init(_ pid: pid_t?) { frontmostPID = pid }
    func activate(pid: pid_t) {
        activated.append(pid)
        if !stuck { frontmostPID = pid }
    }
    func waitUntilFrontmost(pid: pid_t?, timeout: Duration) async -> Bool {
        waitedFor.append(pid)
        return pid == nil ? frontmostPID != nil : frontmostPID == pid
    }
}

/// A sleep the test releases by hand (the clipboard-restore delay).
private final class Gate: @unchecked Sendable {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let lock = NSLock()
    private(set) var requested: [Duration] = []
    func sleep(_ duration: Duration) async {
        await withCheckedContinuation { continuation in
            lock.lock()
            requested.append(duration)
            waiters.append(continuation)
            lock.unlock()
        }
    }
    func open() {
        lock.lock()
        let all = waiters
        waiters = []
        lock.unlock()
        all.forEach { $0.resume() }
    }
    var waiting: Int {
        lock.lock(); defer { lock.unlock() }
        return waiters.count
    }
}

@MainActor @Suite(.serialized) struct PasteBackTests {
    private let pasteboard = NSPasteboard(name: NSPasteboard.Name("dev.qalm.tests.pasteback.\(UUID().uuidString)"))

    private func make(trusted: Bool = true, front: Front = Front(1), gate: Gate = Gate(),
                      notices: RecordingNoticePresenter = RecordingNoticePresenter(),
                      pasteboardGuard: PasteboardGuard = PasteboardGuard(),
                      opened: Box<Int> = Box(0)) -> (PasteBack, PasteKeystrokes) {
        let keys = PasteKeystrokes(pasteboard: pasteboard)
        let paster = PasteBack(pasteboard: pasteboard, keystrokes: keys, pasteboardGuard: pasteboardGuard, notices: notices,
                               isTrusted: { trusted }, openAccessibilitySettings: { opened.value += 1 },
                               frontmost: front, sleep: { await gate.sleep($0) })
        return (paster, keys)
    }

    private func waitForRestoreSleep(_ gate: Gate) async {
        for _ in 0..<50 where gate.waiting == 0 { await Task.yield() }
    }

    @Test func pastesThenPutsTheUsersClipboardBackWithEveryType() async {
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setString("the user's text", forType: .string)
        item.setData(Data("{\\rtf1 rich}".utf8), forType: .rtf)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        let gate = Gate()
        let guardian = PasteboardGuard()
        let (paster, keys) = make(gate: gate, pasteboardGuard: guardian)

        let outcome = await paster.paste(.text("🔥"), into: 42)
        #expect(outcome == .pasted)
        #expect(keys.posted == [.paste])
        #expect(keys.clipboardAtPost == ["🔥"])             // ⌘V saw the pasted content
        #expect(pasteboard.string(forType: .string) == "🔥")  // not restored before the delay
        #expect(pasteboard.types?.contains(LocalPasteboard.transientType) == true)

        await waitForRestoreSleep(gate)
        #expect(gate.requested == [PasteBack.restoreDelay])
        gate.open()
        await paster.settle()
        #expect(pasteboard.string(forType: .string) == "the user's text")
        #expect(pasteboard.data(forType: .rtf) == Data("{\\rtf1 rich}".utf8))
        #expect(guardian.isOwnWrite(changeCount: pasteboard.changeCount))
    }

    @Test func aCopyMadeMeanwhileIsNotOverwritten() async {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("old", forType: .string)
        let gate = Gate()
        let (paster, _) = make(gate: gate)
        #expect(await paster.paste(.text("pasted"), into: 42) == .pasted)
        await waitForRestoreSleep(gate)
        pasteboard.clearContents()
        pasteboard.setString("copied by the user just now", forType: .string)
        gate.open()
        await paster.settle()
        #expect(pasteboard.string(forType: .string) == "copied by the user just now")
    }

    @Test func waitsForTheTargetAppBeforePosting() async {
        defer { pasteboard.releaseGlobally() }
        let front = Front(7)
        let (paster, keys) = make(front: front)
        #expect(await paster.paste(.text("x"), into: 42) == .pasted)
        #expect(front.activated == [42])
        #expect(front.waitedFor == [42])
        #expect(keys.posted == [.paste])
    }

    @Test func aTargetThatNeverComesForwardGetsNoKeystroke() async {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("old", forType: .string)
        let front = Front(7)
        front.stuck = true
        let notices = RecordingNoticePresenter()
        let gate = Gate()
        let (paster, keys) = make(front: front, gate: gate, notices: notices)
        #expect(await paster.paste(.text("answer"), into: 42) == .targetNotFrontmost)
        #expect(keys.posted.isEmpty)                         // nothing lands in the wrong app
        #expect(pasteboard.string(forType: .string) == "answer")   // ⌘V by hand still works
        #expect(gate.waiting == 0)                           // and it is not taken away again
        #expect(notices.shown.first?.title == "Copied, not pasted")
    }

    @Test func withoutAccessibilityTheContentStaysAndTheNoticeOffersSettings() async {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("old", forType: .string)
        let notices = RecordingNoticePresenter()
        let opened = Box(0)
        let front = Front(7)
        let gate = Gate()
        let (paster, keys) = make(trusted: false, front: front, gate: gate, notices: notices, opened: opened)
        #expect(await paster.paste(.text("🔥"), into: 42, what: "The emoji") == .needsAccessibility)
        #expect(keys.posted.isEmpty)
        #expect(front.activated.isEmpty)
        #expect(pasteboard.string(forType: .string) == "🔥")
        #expect(gate.waiting == 0)
        let notice = notices.shown.first
        #expect(notice?.title == "Copied, not pasted")
        #expect(notice?.message.hasPrefix("The emoji is on the clipboard. Press ⌘V") == true)
        #expect(notice?.actions.map(\.title) == ["Open Accessibility Settings"])
        notices.click("openAccessibility", in: PasteBack.noticeID)
        #expect(opened.value == 1)
    }

    @Test func aRefusedKeystrokeIsReportedNotSwallowed() async {
        defer { pasteboard.releaseGlobally() }
        let notices = RecordingNoticePresenter()
        let (paster, keys) = make(notices: notices)
        keys.error = KeystrokeError.accessibilityNotGranted
        #expect(await paster.paste(.text("x"), into: 42) == .needsAccessibility)
        #expect(notices.shown.count == 1)
        #expect(pasteboard.string(forType: .string) == "x")
    }

    @Test func snapshotsAreCappedAndSkipFilePromises() {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setData(Data(count: 2048), forType: NSPasteboard.PasteboardType("dev.qalm.tests.blob"))
        #expect(PasteboardSnapshot.capture(pasteboard, maxBytes: 1024) == .failure(.tooLarge))
        #expect((try? PasteboardSnapshot.capture(pasteboard).get())?.items.first?.first?.data.count == 2048)
        pasteboard.clearContents()
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"))
        #expect(PasteboardSnapshot.capture(pasteboard) == .failure(.filePromise))
    }
}
