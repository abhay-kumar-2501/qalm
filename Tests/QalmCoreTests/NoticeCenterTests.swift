import CoreGraphics
import Foundation
import Testing
@testable import QalmCore

/// Notices on the Island: every one can be dismissed, informational ones end by themselves,
/// urgent ones expire (Island round 2, C12, C13, C17, E#15).
@MainActor @Suite struct NoticeCenterTests {
    /// A notice center on a bus with a listener (the Island's stand-in: the bus keeps transients
    /// only while something listens). Made inside each test so everything, pending expiries
    /// included, is released on the main actor when the test ends.
    private func makeCenter() -> (NoticeCenter, ActivityCenter, ObservationToken) {
        let activities = ActivityCenter(scheduler: ManualScheduler())
        let listener = activities.observe { _ in }
        return (NoticeCenter(activities: activities, islandIsListening: { true }), activities, listener)
    }

    @Test func aNoticeWithoutActionsGetsADefaultDismissAndEndsByItself() {
        let (center, activities, listener) = makeCenter()
        defer { withExtendedLifetime(listener) {} }
        center.show(Notice(id: "info", title: "Copied", message: "Copied to the clipboard."))
        let posted = activities.current.first
        #expect(posted?.id == "notice.info")
        #expect(posted?.actions.map(\.id) == [Notice.dismissActionID])
        #expect(posted?.actions.map(\.title) == ["Dismiss"])
        // Not `.ongoing`: the Island ends it after its 8 s echo, so nothing lingers.
        #expect(posted?.lifetime == .transient(seconds: Notice.informationalSeconds))
        posted?.actions.first?.run()
        #expect(activities.current.isEmpty)
    }

    /// V3: the Island draws a notice's primary action filled; the center says which it is.
    @Test func theIslandCanAskAnActionsRole() {
        let (center, activities, listener) = makeCenter()
        defer { withExtendedLifetime(listener) {} }
        center.show(Notice(id: "full", title: "T", message: "M",
                           actions: [Notice.Action(id: "choose", title: "Choose", role: .primary),
                                     Notice.Action(id: "ok", title: "OK", role: .cancel)]))
        #expect(activities.current.first?.actions.map(\.symbol) == ["", ""])   // no stand-in symbols
        #expect(center.islandRole(ofAction: "choose", activityID: "notice.full") == .primary)
        #expect(center.islandRole(ofAction: "ok", activityID: "notice.full") == .cancel)
        #expect(center.islandRole(ofAction: "choose", activityID: "notice.other") == nil)
        center.dismiss(id: "full")
        #expect(center.islandRole(ofAction: "choose", activityID: "notice.full") == nil)
        #expect(RecordingNoticePresenter().islandRole(ofAction: "choose", activityID: "notice.full") == nil)
    }

    @Test func aNoticeWithActionsKeepsThemAndStaysUntilAnswered() {
        let (center, activities, listener) = makeCenter()
        defer { withExtendedLifetime(listener) {} }
        let clicked = Counter()
        center.show(Notice(id: "ask", title: "T", message: "M",
                           actions: [Notice.Action(id: "ok", title: "OK") { clicked.value += 1 }]))
        let posted = activities.current.first
        #expect(posted?.lifetime == .ongoing)
        #expect(posted?.actions.map(\.id) == ["ok"])
        posted?.actions.first?.run()
        #expect(clicked.value == 1)
        #expect(activities.current.isEmpty)
    }

    @Test func anUrgentNoticeExpiresAndCanBeDismissed() {
        let (center, activities, listener) = makeCenter()
        defer { withExtendedLifetime(listener) {} }
        center.show(Notice(id: "u", title: "T", message: "M", urgency: .urgent))
        let bare = activities.current.first
        #expect(bare?.lifetime == .transient(seconds: Notice.urgentExpirySeconds))
        #expect(bare?.actions.map(\.id) == [Notice.dismissActionID])

        center.show(Notice(id: "v", title: "T", message: "M", urgency: .urgent,
                           actions: [Notice.Action(id: "open", title: "Open")]))
        let withAction = activities.current.first { $0.id == "notice.v" }
        #expect(withAction?.actions.map(\.id) == ["open", Notice.dismissActionID])
        #expect(withAction?.urgency == .urgent)
    }

    @Test func anUrgentNoticeWithItsOwnCancelOrThreeActionsAddsNothing() {
        let cancel = Notice(id: "a", title: "", message: "", urgency: .urgent,
                            actions: [Notice.Action(id: "go", title: "Go"), Notice.Action(id: "no", title: "Not now", role: .cancel)])
        #expect(cancel.islandActions.map(\.id) == ["go", "no"])
        let full = Notice(id: "b", title: "", message: "", urgency: .urgent,
                          actions: (1...3).map { Notice.Action(id: "x\($0)", title: "X") })
        #expect(full.islandActions.count == 3)
    }

    @Test func theIconIsQuietUnlessItIsAProblem() {
        #expect(!Notice(id: "a", title: "", message: "", symbol: "doc.on.clipboard").isProblem)
        #expect(Notice(id: "b", title: "", message: "").isProblem)   // the default warning triangle
        #expect(Notice(id: "c", title: "", message: "", symbol: "bell", urgency: .urgent).isProblem)
        let (center, activities, listener) = makeCenter()
        defer { withExtendedLifetime(listener) {} }
        center.show(Notice(id: "a", title: "", message: "", symbol: "doc.on.clipboard"))
        center.show(Notice(id: "b", title: "", message: ""))
        #expect(activities.current.first { $0.id == "notice.a" }?.glyph.tint == .muted)
        #expect(activities.current.first { $0.id == "notice.b" }?.glyph.tint == .caution)
    }

    @Test func panelsStackFromTheLowestOneInsteadOfOverlapping() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 860)
        let size = CGSize(width: 360, height: 100)
        let first = NoticeCenter.stackedOrigin(in: visible, size: size, below: [])
        #expect(first == CGPoint(x: 1440 - 360 - 16, y: 900 - 16 - 100))
        // A second panel goes under the first, whatever the first's real height was.
        let tall = CGRect(origin: CGPoint(x: first.x, y: first.y - 80), size: CGSize(width: 360, height: 180))
        let second = NoticeCenter.stackedOrigin(in: visible, size: size, below: [first.y, tall.minY])
        #expect(second.y + size.height <= tall.minY - 8)
        #expect(second.y >= visible.minY)
        // Never below the visible area.
        let low = NoticeCenter.stackedOrigin(in: visible, size: size, below: [visible.minY + 10])
        #expect(low.y == visible.minY)
    }

    /// A notice the bus ended or let expire is forgotten by the center too.
    @Test func endedAndExpiredNoticesArePruned() {
        let scheduler = ManualScheduler()
        let activities = ActivityCenter(scheduler: scheduler)
        let listener = activities.observe { _ in }
        defer { withExtendedLifetime(listener) {} }
        let center = NoticeCenter(activities: activities, islandIsListening: { true })
        center.show(Notice(id: "info", title: "Copied", message: "Copied."))
        center.show(Notice(id: "ask", title: "T", message: "M",
                           actions: [Notice.Action(id: "ok", title: "OK", role: .primary)]))
        #expect(center.islandNoticeIDs == ["info", "ask"])
        scheduler.fireAll()                                   // the informational notice runs out on the bus
        #expect(center.islandNoticeIDs == ["ask"])
        activities.end(id: "notice.ask")
        #expect(center.islandNoticeIDs.isEmpty)
    }
}
