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
    var frontmostBundleID: String? = "com.example.editor"
    var stuck = false
    /// Runs while qalm's key window is being waited out (a copy can land in that gap).
    var duringKeyWindowWait: (@MainActor () -> Void)?
    var keyWindowWaits = 0
    var activated: [pid_t] = []
    var waitedFor: [pid_t?] = []
    /// When set, the next wait for the target holds until the test opens this gate.
    var hold: Gate?
    init(_ pid: pid_t?) { frontmostPID = pid }
    func activate(pid: pid_t) {
        activated.append(pid)
        if !stuck { frontmostPID = pid }
    }
    func waitUntilFrontmost(pid: pid_t?, timeout: Duration) async -> Bool {
        waitedFor.append(pid)
        if let gate = hold {
            hold = nil
            await gate.sleep(timeout)
        }
        return pid == nil ? frontmostPID != nil : frontmostPID == pid
    }
    func waitUntilNoOwnKeyWindow(timeout: Duration) async {
        keyWindowWaits += 1
        duringKeyWindowWait?()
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

    /// Releases every restore sleep, including a cancelled one and one that starts a little
    /// later, then waits for the current restore.
    private func openUntilSettled(_ gate: Gate, _ paster: PasteBack) async {
        for _ in 0..<50 {
            await Task.yield()
            gate.open()
        }
        await paster.settle()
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

    @Test func aSecureFieldKeepsTheTextOnTheClipboardAndSaysSo() async {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("old", forType: .string)
        let notices = RecordingNoticePresenter()
        let gate = Gate()
        let (paster, keys) = make(gate: gate, notices: notices)
        keys.error = KeystrokeError.secureInputActive
        #expect(await paster.paste(.text("hunter2"), into: 42) == .secureField)
        #expect(keys.posted.isEmpty)
        #expect(notices.shown.first?.title == "Copied — paste it yourself (secure field)")
        #expect(pasteboard.string(forType: .string) == "hunter2")   // left there, not restored
        #expect(gate.waiting == 0)
    }

    @Test @MainActor func thePosterSendsNothingWhileSecureInputIsOn() {
        let secure = KeystrokePoster(isSecureInput: { true })
        #expect(throws: KeystrokeError.secureInputActive) { try secure.post(.paste) }
    }

    @Test func secureInputElsewhereDoesNotBlockPasting() {
        // Terminal's Secure Keyboard Entry is on, but the paste goes to another app.
        #expect(!SecureInput.blocksPaste(systemEnabled: true, ownerPID: 100, frontmostPID: 200, focusedIsSecureField: false))
        #expect(!SecureInput.blocksPaste(systemEnabled: true, ownerPID: nil, frontmostPID: 200, focusedIsSecureField: false))
        #expect(!SecureInput.blocksPaste(systemEnabled: false, ownerPID: 200, frontmostPID: 200, focusedIsSecureField: true))
        // The app in front owns it, or the focused field is a password field.
        #expect(SecureInput.blocksPaste(systemEnabled: true, ownerPID: 200, frontmostPID: 200, focusedIsSecureField: false))
        #expect(SecureInput.blocksPaste(systemEnabled: true, ownerPID: nil, frontmostPID: 200, focusedIsSecureField: true))
    }

    @Test func twoQuickPastesStillRestoreTheUsersClipboard() async {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("mine", forType: .string)
        let gate = Gate()
        let (paster, keys) = make(gate: gate)
        #expect(await paster.paste(.text("first"), into: 42) == .pasted)
        #expect(await paster.paste(.text("second"), into: 42) == .pasted)   // within the restore delay
        #expect(keys.clipboardAtPost == ["first", "second"])
        await waitForRestoreSleep(gate)
        gate.open()
        await paster.settle()
        #expect(pasteboard.string(forType: .string) == "mine")              // not "first"
    }

    /// The restore carries the Transient marker. A later paste must not read it back as private
    /// content and leave its own text on the clipboard for good.
    @Test func twoPasteBacksInARowRestoreTheOriginalBothTimes() async {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("mine", forType: .string)
        let gate = Gate()
        let notices = RecordingNoticePresenter()
        let (paster, keys) = make(gate: gate, notices: notices)
        for text in ["first", "second"] {
            #expect(await paster.paste(.text(text), into: 42) == .pasted)
            await waitForRestoreSleep(gate)
            #expect(gate.waiting == 1)
            gate.open()
            await paster.settle()
            #expect(pasteboard.string(forType: .string) == "mine")
        }
        #expect(keys.clipboardAtPost == ["first", "second"])
        #expect(notices.shown.isEmpty)   // no "was private, so it was left alone"
    }

    /// A second paste asked for while the first is still waiting for its app runs after it, so
    /// it never captures the first one's content as the user's clipboard.
    @Test func twoConcurrentPastesRestoreTheOriginal() async {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("mine", forType: .string)
        let front = Front(7)
        let hold = Gate()
        front.hold = hold
        let gate = Gate()
        let notices = RecordingNoticePresenter()
        let (paster, keys) = make(front: front, gate: gate, notices: notices)
        let first = Task { @MainActor in await paster.paste(.text("first"), into: 42) }
        for _ in 0..<50 where hold.waiting == 0 { await Task.yield() }
        #expect(hold.waiting == 1)                                          // the first is mid-paste
        let second = Task { @MainActor in await paster.paste(.text("second"), into: 42) }
        for _ in 0..<20 { await Task.yield() }
        hold.open()
        #expect(await first.value == .pasted)
        #expect(await second.value == .pasted)
        #expect(keys.clipboardAtPost == ["first", "second"])
        #expect(notices.shown.isEmpty)
        await openUntilSettled(gate, paster)
        #expect(pasteboard.string(forType: .string) == "mine")
    }

    /// Real clipboards carry extra types (Safari's web archive, `dyn.*` types). The common types
    /// are still put back; only the extras are let go.
    @Test func aClipboardWithExtraTypesIsRestoredAsText() async {
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setString("from a web page", forType: .string)
        item.setData(Data("archive".utf8), forType: NSPasteboard.PasteboardType("com.apple.webarchive"))
        item.setData(Data("dyn".utf8), forType: NSPasteboard.PasteboardType("dyn.ah62d4rv4gu8y6y4grf0gn5xbrzw1gydcr7u1e3cytf2gn"))
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        let gate = Gate()
        let notices = RecordingNoticePresenter()
        let (paster, keys) = make(gate: gate, notices: notices)
        #expect(await paster.paste(.text("answer"), into: 42) == .pasted)
        #expect(keys.posted == [.paste])
        await waitForRestoreSleep(gate)
        #expect(gate.waiting == 1)                                          // a restore is scheduled
        gate.open()
        await paster.settle()
        #expect(pasteboard.string(forType: .string) == "from a web page")
        #expect(notices.shown.isEmpty)                                      // no "can't put back"
    }

    /// Only a clipboard with no common type at all is left alone (and the notice says why).
    @Test func aClipboardWithNoCommonTypeIsLeftAlone() async {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setData(Data("cells".utf8), forType: NSPasteboard.PasteboardType("com.example.spreadsheet-cells"))
        let gate = Gate()
        let notices = RecordingNoticePresenter()
        let (paster, _) = make(gate: gate, notices: notices)
        #expect(await paster.paste(.text("answer"), into: 42) == .pasted)
        #expect(gate.waiting == 0)
        #expect(notices.shown.first?.message.contains("a kind qalm cannot put back") == true)
    }

    /// A second paste inside the first one's restore window that fails still gives the user's
    /// clipboard back.
    @Test func aFailedSecondPasteStillRestoresTheOriginal() async {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("mine", forType: .string)
        let front = Front(7)
        let gate = Gate()
        let (paster, keys) = make(front: front, gate: gate)
        #expect(await paster.paste(.text("first"), into: 42) == .pasted)
        await waitForRestoreSleep(gate)
        front.frontmostPID = 7
        front.stuck = true
        #expect(await paster.paste(.text("second"), into: 42) == .targetNotFrontmost)
        #expect(keys.clipboardAtPost == ["first"])
        #expect(pasteboard.string(forType: .string) == "second")
        await openUntilSettled(gate, paster)
        #expect(pasteboard.string(forType: .string) == "mine")
    }

    // MARK: Content the caller already wrote (the clipboard history panel)

    @Test func anAlreadyWrittenItemIsPastedAndKept() async {
        defer { pasteboard.releaseGlobally() }
        let gate = Gate()
        let front = Front(7)
        let (paster, keys) = make(front: front, gate: gate)
        pasteboard.clearContents()
        pasteboard.setString("picked", forType: .string)
        #expect(await paster.paste(alreadyWritten: pasteboard.changeCount, into: 42) == .pasted)
        #expect(front.activated == [42])
        #expect(keys.clipboardAtPost == ["picked"])
        #expect(gate.waiting == 0)                                          // never restored over
        #expect(pasteboard.string(forType: .string) == "picked")
    }

    @Test func anAlreadyWrittenItemIsNotPastedIntoTheWrongApp() async {
        defer { pasteboard.releaseGlobally() }
        let front = Front(7)
        front.stuck = true
        let notices = RecordingNoticePresenter()
        let (paster, keys) = make(front: front, notices: notices)
        pasteboard.clearContents()
        pasteboard.setString("picked", forType: .string)
        #expect(await paster.paste(alreadyWritten: pasteboard.changeCount, into: 42) == .targetNotFrontmost)
        #expect(keys.posted.isEmpty)
        #expect(pasteboard.string(forType: .string) == "picked")
        #expect(notices.shown.first?.title == "Copied, not pasted")
    }

    @Test func anAlreadyWrittenItemReplacedMeanwhileIsNotPasted() async {
        defer { pasteboard.releaseGlobally() }
        let (paster, keys) = make()
        pasteboard.clearContents()
        pasteboard.setString("picked", forType: .string)
        let written = pasteboard.changeCount
        pasteboard.clearContents()
        pasteboard.setString("copied by the user", forType: .string)
        #expect(await paster.paste(alreadyWritten: written, into: 42) == .clipboardChanged)
        #expect(keys.posted.isEmpty)
    }

    /// Picking an item keeps it: a restore still pending from an earlier paste is dropped.
    @Test func anAlreadyWrittenItemCancelsAPendingRestore() async {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("mine", forType: .string)
        let gate = Gate()
        let (paster, _) = make(gate: gate)
        #expect(await paster.paste(.text("emoji"), into: 42) == .pasted)
        await waitForRestoreSleep(gate)
        pasteboard.clearContents()
        pasteboard.setString("picked", forType: .string)
        #expect(await paster.paste(alreadyWritten: pasteboard.changeCount, into: 42) == .pasted)
        gate.open()
        await paster.settle()
        #expect(pasteboard.string(forType: .string) == "picked")
    }

    @Test func oneSharedPathAcrossFeatures() {
        let settings = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
        let context = AppContext(hotkeys: HotkeyCenter(settings: settings, systemShortcuts: FakeSystemShortcuts(),
                                                       registrar: FakeRegistrar(), observeWorkspace: false),
                                 settings: settings, secrets: PasteBackNoSecrets(), permissions: PermissionCenter(),
                                 commandBar: CommandBarController(), confirm: ConfirmationPresenter(),
                                 keystrokes: KeystrokePoster(), pasteboardGuard: PasteboardGuard(),
                                 fileSearch: FileSearch(), power: PowerState(), log: Log(), settingsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("qalm-test-\(UUID().uuidString)", isDirectory: true))
        // Emoji, answers, snippets and Replace all reach for this one instance.
        #expect(context.pasteBack === context.pasteBack)
    }

    @Test func aConcealedClipboardIsLeftToItsOwner() async {
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setString("hunter2", forType: .string)
        item.setData(Data(), forType: PasteboardSnapshot.concealedType)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        let gate = Gate()
        let notices = RecordingNoticePresenter()
        let (paster, _) = make(gate: gate, notices: notices)
        #expect(await paster.paste(.text("answer"), into: 42) == .pasted)
        #expect(gate.waiting == 0)                                          // no restore scheduled
        #expect(pasteboard.string(forType: .string) == "answer")
        #expect(notices.shown.first?.id == PasteBack.noRestoreNoticeID)
        #expect(notices.shown.first?.message.contains("now on your clipboard") == true)
    }

    @Test func remoteDesktopsAndVirtualMachinesKeepThePastedContent() async {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("mine", forType: .string)
        let front = Front(7)
        front.frontmostBundleID = "com.microsoft.rdc.macos"
        let gate = Gate()
        let (paster, keys) = make(front: front, gate: gate)
        #expect(await paster.paste(.text("answer"), into: 42) == .pasted)
        #expect(keys.posted == [.paste])
        #expect(gate.waiting == 0)
        #expect(pasteboard.string(forType: .string) == "answer")
        #expect(PasteBack.remoteTargets.isSuperset(of: ["com.parallels.desktop.console", "com.vmware.fusion", "com.utmapp.UTM",
                                                         "com.apple.ScreenSharing", "com.p5sys.jump.mac.viewer"]))
    }

    @Test func aCopyJustBeforeTheKeystrokeAbortsThePaste() async {
        defer { pasteboard.releaseGlobally() }
        let front = Front(7)
        let board = pasteboard
        front.duringKeyWindowWait = {
            board.clearContents()
            board.setString("copied by the user", forType: .string)
        }
        let notices = RecordingNoticePresenter()
        let (paster, keys) = make(front: front, notices: notices)
        #expect(await paster.paste(.text("answer"), into: 42) == .clipboardChanged)
        #expect(front.keyWindowWaits == 1)
        #expect(keys.posted.isEmpty)
        #expect(pasteboard.string(forType: .string) == "copied by the user")
        #expect(notices.shown.first?.title == "Not pasted")
    }

    @Test func theRestoreWaitsLongEnoughForSlowApps() {
        #expect(PasteBack.restoreDelay >= .milliseconds(1500))
    }

    @Test func onlyCommonTypesAreRead() {
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setString("text", forType: .string)
        item.setData(Data("private".utf8), forType: NSPasteboard.PasteboardType("com.example.private-format"))
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        let snapshot = try? PasteboardSnapshot.capture(pasteboard).get()
        #expect(snapshot?.items.first?.map(\.type) == [NSPasteboard.PasteboardType.string.rawValue])
        #expect(snapshot?.hadOtherContent == false)   // the text is put back; the private type is let go
        pasteboard.clearContents()
        pasteboard.setData(Data("x".utf8), forType: NSPasteboard.PasteboardType("com.example.private-format"))
        #expect((try? PasteboardSnapshot.capture(pasteboard).get())?.hadOtherContent == true)
    }

    @Test func snapshotsAreCappedAndSkipFilePromises() {
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setData(Data(count: 2048), forType: .png)
        #expect(PasteboardSnapshot.capture(pasteboard, maxBytes: 1024) == .failure(.tooLarge))
        #expect((try? PasteboardSnapshot.capture(pasteboard).get())?.items.first?.first?.data.count == 2048)
        pasteboard.clearContents()
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"))
        #expect(PasteboardSnapshot.capture(pasteboard) == .failure(.filePromise))
    }
}

private struct PasteBackNoSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

@Suite(.serialized) struct AppleScriptLaneTests {
    @Test func scriptsRunOffTheMainThreadWithATimeoutAndReportErrors() async {
        #expect(await AppleScriptLane.runsOnMainThread() == false)
        #expect(await AppleScriptLane.run("return 1") == .succeeded("1"))
        #expect(await AppleScriptLane.run("error number -1743") == .failed(-1743))
        #expect(AppleScriptLane.wrapped("beep", timeout: 5) == "with timeout of 5 seconds\nbeep\nend timeout")
    }

    @Test func stoppingTheCallerReturnsAtOnce() async {
        // A script that is still running on the lane (a semaphore stands in for "delay 1"): Stop must not wait for it.
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let blocking = Self.blockingScript(started: started, release: release)
        let task = Task { await AppleScriptLane.run("delay 1", timeout: 5, execute: blocking) }
        #expect(await Task.detached { Self.waitSync(started, seconds: 10) }.value)
        let start = ContinuousClock.now
        task.cancel()
        #expect(await task.value == .cancelled)
        #expect(ContinuousClock.now - start < .milliseconds(500))
        release.signal()
    }

    private static func blockingScript(started: DispatchSemaphore, release: DispatchSemaphore) -> @Sendable (String) -> AppleScriptLane.Outcome {
        { _ in started.signal(); release.wait(); return .succeeded("1") }
    }

    private static func waitSync(_ semaphore: DispatchSemaphore, seconds: Double) -> Bool {
        semaphore.wait(timeout: .now() + seconds) == .success
    }

    @Test func aScriptCancelledBeforeItsTurnNeverRuns() async {
        let ran = LockedFlag()
        let task = Task { () -> AppleScriptLane.Outcome in
            while !Task.isCancelled { await Task.yield() }
            return await AppleScriptLane.run("beep", timeout: 5) { _ in ran.set(); return .succeeded(nil) }
        }
        task.cancel()
        #expect(await task.value == .cancelled)
        #expect(await AppleScriptLane.runsOnMainThread() == false)   // drains the lane: anything queued has run by now
        #expect(ran.value == false)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
}
