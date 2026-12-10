import Foundation
import QalmCore
import Testing
@testable import QalmTelemetry

/// With the Island off nobody watches the activity bus, so the network test must say how it went
/// some other way: one notice, for a result and for a failure (audit MB-3).
@MainActor @Suite struct NetworkTestNoticeTests {
    func make(_ runner: FakeRunner, observed: Bool) -> (NetworkTestModel, Harness, RecordingNoticePresenter) {
        let h = Harness(catalog: [Catalog.descriptor("network.isExpensive", .none, history: false),
                                  Catalog.descriptor("network.isConstrained", .none, history: false)])
        h.hub.publish("network.isExpensive", .flag(false))
        h.hub.publish("network.isConstrained", .flag(false))
        let hub = h.hub
        let notices = RecordingNoticePresenter()
        let model = NetworkTestModel(runner: runner, hub: { hub }, confirm: h.confirm, activities: h.activities,
                                     notices: notices, isObserved: { observed })
        return (model, h, notices)
    }

    @Test func aResultWithNoObserverPostsExactlyOneNotice() async {
        let runner = FakeRunner(.output(ProcessOutput(status: 0, standardOutput: Data(NetworkTestTests.sample.utf8))))
        let (model, _, notices) = make(runner, observed: false)
        await model.start()
        #expect(notices.shown.count == 1)
        #expect(notices.shown.first?.title == "Network test done")
        #expect(notices.shown.first?.message.contains("142") == true)
    }

    @Test func aFailureWithNoObserverPostsExactlyOneNotice() async {
        let runner = FakeRunner(.output(ProcessOutput(status: 1, standardOutput: Data(), standardError: Data("no route".utf8))))
        let (model, _, notices) = make(runner, observed: false)
        await model.start()
        #expect(notices.shown.count == 1)
        #expect(notices.shown.first?.title == "Network test failed")
        #expect(notices.shown.first?.message == "no route")
    }

    @Test func anObservedBusKeepsItsOwnReportAndPostsNoNotice() async {
        let runner = FakeRunner(.output(ProcessOutput(status: 0, standardOutput: Data(NetworkTestTests.sample.utf8))))
        let (model, h, notices) = make(runner, observed: true)
        await model.start()
        #expect(notices.shown.isEmpty)
        #expect(h.activities.posted.last?.id == NetworkTestModel.activityID + ".result")
    }

    @Test func cancellingPostsNoNotice() async {
        let runner = FakeRunner(.hang)
        let (model, _, notices) = make(runner, observed: false)
        let run = Task { @MainActor in await model.start() }
        while !model.isRunning { await Task.yield() }
        model.cancel()
        await run.value
        #expect(notices.shown.isEmpty)
    }

    // MARK: Save panels (audit MB-2, MB-30)

    @MainActor private final class World {
        var front: pid_t? = 100
        var log: [String] = []
        var saved: [URL] = []
        lazy var focus = FocusReturn(
            ownPID: 1, frontmost: { [unowned self] in front }, isRunning: { _ in true },
            isActive: { true }, activate: { [unowned self] in log.append("focus \($0)") }, deactivate: {})
    }

    @Test func aSavePanelBringsQalmForwardFirstAndHandsFocusBack() {
        let w = World()
        let target = URL(fileURLWithPath: "/tmp/out.json")
        SavePanelFlow.present(focus: w.focus, activate: { w.log.append("activate") }, otherWindowOpen: { false },
                              show: { done in w.log.append("show"); done(target) }, onURL: { w.saved.append($0) })
        #expect(w.log == ["activate", "show", "focus 100"])
        #expect(w.saved == [target])
    }

    @Test func aVisibleFloatingPanelDoesNotKeepQalmActiveAfterTheSave() {
        // Mac Stats is on screen as a panel while the save panel is up: panels do not count.
        let open = SavePanelFlow.isActivatingWindowOpen([(isVisible: true, isPanel: true), (isVisible: true, isPanel: true)])
        #expect(!open)
        #expect(SavePanelFlow.isActivatingWindowOpen([(isVisible: true, isPanel: false)]))
        #expect(!SavePanelFlow.isActivatingWindowOpen([(isVisible: false, isPanel: false)]))
        let w = World()
        SavePanelFlow.present(focus: w.focus, activate: {}, otherWindowOpen: { open },
                              show: { done in done(nil) }, onURL: { _ in })
        #expect(w.log == ["focus 100"], "focus goes back to the app the user came from")
    }

    @Test func aCancelledSavePanelWritesNothingButStillHandsFocusBack() {
        let w = World()
        SavePanelFlow.present(focus: w.focus, activate: {}, otherWindowOpen: { false },
                              show: { done in done(nil) }, onURL: { w.saved.append($0) })
        #expect(w.saved.isEmpty)
        #expect(w.log == ["focus 100"])
    }

    @Test func aFailedSaveShowsANotice() {
        struct Boom: Error {}
        let notices = RecordingNoticePresenter()
        SavePanelFlow.write(to: URL(fileURLWithPath: "/tmp/a.json"), notices: notices, log: Log(), what: "snapshot") {
            throw Boom()
        }
        #expect(notices.shown.count == 1)
        #expect(notices.shown.first?.title == "Could not save")
    }
}
