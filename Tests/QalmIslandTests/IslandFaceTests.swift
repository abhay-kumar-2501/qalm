import AppKit
import CoreGraphics
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmIsland

/// How activities read on the Island (sentence case, exact values) and how the wings are measured.
@MainActor @Suite struct IslandFaceTests {
    @Test func textIsShownAsPostedNeverRecased() {
        let activity = Activity(id: "power.plug", kind: .power, lifetime: .transient(seconds: 4),
                                glyph: ActivityGlyph(symbol: "bolt.fill"), readout: .text("67 W"),
                                title: "Charger connected", subtitle: "USB-C Power Adapter")
        let face = IslandFace(activity)
        #expect(face.title == "Charger connected")
        #expect(face.value == .text("67 W"))
        #expect(face.subtitle == "USB-C Power Adapter")
        #expect(face.level == nil)
        #expect(face.tone == .plain)
    }

    @Test func colourOnlyWhereTheMeaningHasOne() {
        let mic = Activity(id: "privacy.mic", kind: .privacy, lifetime: .ongoing,
                           glyph: ActivityGlyph(symbol: "mic.fill", tint: .caution), readout: .text("Live"), title: "Mic")
        let camera = Activity(id: "privacy.camera", kind: .privacy, lifetime: .ongoing,
                              glyph: ActivityGlyph(symbol: "video.fill", tint: .normal), readout: .text("Live"), title: "Cam")
        let accent = Activity(id: "claude.done", kind: .claude, lifetime: .transient(seconds: 4),
                              glyph: ActivityGlyph(symbol: "sparkle", tint: .accent), readout: .none, title: "Done")
        #expect(IslandFace(mic).tone == .caution)
        #expect(IslandFace(camera).tone == .camera)
        #expect(IslandFace(accent).tone == .plain)               // no teal tints in the Island
    }

    @Test func levelWithoutAnExactValueReadsAsAPercentage() {
        let face = IslandFace(Activity(id: "x", kind: .audio, lifetime: .transient(seconds: 1), glyph: ActivityGlyph(symbol: "s"),
                                       readout: .level(0.5), title: "Volume"))
        #expect(face.value == .text("50%"))
        #expect(IslandFace.percent(0.624) == "62%")
    }

    @Test func templatesKeepTheWidthWhileDigitsChange() {
        #expect(IslandText.template("62%") == "00%")
        #expect(IslandText.template("412 nits") == "000 nits")
        #expect(IslandText.width("62%") == IslandText.width("98%"))
        #expect(IslandText.width("100%") > IslandText.width("98%"))
        #expect(IslandText.width("") == 0)
    }

    @Test func wingsAreMeasuredNotEstimated() {
        let narrow = IslandText.wingContent(IslandFace(symbol: "s", tone: .plain, value: .text("On"), title: "Mic"))
        let wide = IslandText.wingContent(IslandFace(symbol: "s", tone: .plain, value: .text("AirPods Pro"), title: "Out"))
        #expect(narrow.right == IslandText.width("On"))
        #expect(wide.right == IslandText.width("AirPods Pro"))
        #expect(narrow.right < wide.right)
        #expect(narrow.left == IslandSymbolView.width(battery: false))
        // A level reserves room for 100% so the wings never move while a key is held.
        let level = IslandText.wingContent(IslandFace(symbol: "s", tone: .plain, value: .text("6%"), level: 0.06, title: "V"))
        #expect(level.right == IslandText.width("100%"))
        #expect(level.bar)
    }

    @Test func motionFollowsTheSpecAndReduceMotionCrossFades() {
        // Only checks which branch is picked; SwiftUI animations are opaque values.
        #expect(IslandStage.animation(from: .closed, to: .expanded(height: 150), reduceMotion: true)
                == .easeInOut(duration: IslandConstants.crossFade))
        #expect(IslandStage.animation(from: .closed, to: .expanded(height: 150), reduceMotion: false)
                == .spring(response: IslandConstants.openResponse, dampingFraction: IslandConstants.openDamping))
        #expect(IslandStage.animation(from: .closed, to: .wings(wing: 40, strip: 0), reduceMotion: false)
                == .spring(response: IslandConstants.peekResponse, dampingFraction: IslandConstants.peekDamping))
    }
}

/// V1: every wing piece is drawn at no more than the width the planner budgeted for it. Before,
/// the planner budgeted a 16 pt symbol and the view drew it in an 18 pt frame (and the battery
/// glyph 26.9 pt in 26), so a one-sided wing cut its text ("Awa…", "Playi…").
@MainActor @Suite struct IslandWingFitTests {
    func fitting(_ view: some View) -> CGSize { NSHostingView(rootView: view).fittingSize }

    var faces: [IslandFace] {
        var battery = IslandBatteryState()
        battery.percent = 82
        battery.charging = true
        battery.onAC = true
        return [
            IslandFace(symbol: "cup.and.saucer", tone: .plain, value: .text("Awake"), title: "Keeping awake"),
            IslandFace(symbol: "music.note", tone: .plain, value: .text("Playing"), title: "Music"),
            IslandFace(symbol: "speaker.wave.2.fill", tone: .plain, value: .text("62%"), level: 0.62, title: "Volume"),
            .battery(battery, title: "Charging", compact: true),
        ]
    }

    @Test func theDrawnPiecesAreNoWiderThanPlanned() {
        for face in faces {
            let pieces = IslandText.wingContent(face)
            #expect(pieces.leading == .glyph && pieces.trailing == .value)
            #expect(fitting(IslandSymbolView(face: face)).width <= pieces.left + 0.5, "\(face.title): symbol")
            #expect(fitting(IslandValueView(value: face.value)).width <= pieces.right + 0.5, "\(face.title): value")
            #expect(fitting(IslandValueView(value: face.value, size: IslandConstants.minimumFontSize)).width
                    <= pieces.compactRight + 0.5, "\(face.title): compact value")
        }
    }

    @Test func everyLayoutHoldsItsPieces() {
        let spans: [(CGFloat?, CGFloat?)] = [(300, 300), (nil, 120), (14, 200), (200, 14), (60, 300), (300, 60)]
        let pad = 2 * IslandConstants.wingPadding
        var layouts = Set<String>()
        for face in faces {
            let pieces = IslandText.wingContent(face)
            for (left, right) in spans {
                guard case .wings(let wings) = IslandPlanner.collapsedMode(pieces, leftSpan: left, rightSpan: right) else {
                    continue
                }
                let value = pieces.trailingWidth(compact: wings.compact)
                switch wings.layout {
                case .split:
                    #expect(wings.left - pad >= pieces.left)
                    #expect(wings.right - pad >= value)
                    layouts.insert("split")
                case .left:
                    #expect(wings.left - pad >= pieces.left + IslandConstants.symbolGap + value)
                    layouts.insert("left")
                case .right:
                    #expect(wings.right - pad >= pieces.left + IslandConstants.symbolGap + value)
                    layouts.insert("right")
                case .symbol(let onLeft):
                    #expect((onLeft ? wings.left : wings.right) - pad >= pieces.left)
                }
            }
        }
        #expect(layouts == ["split", "left", "right"])
    }
}

/// The expanded Island's buttons (V3, V5) and the faces' text (V6, V7).
@MainActor @Suite struct IslandExpandedContentTests {
    func present(_ activities: [Activity], in content: IslandContentModel) {
        var arbiter = IslandArbiter()
        for activity in activities { arbiter.post(activity, now: t0) }
        content.presentation = arbiter.presentation()
    }

    /// V3: a notice's buttons are their titles alone (no hollow stand-in circle), the primary filled.
    @Test func noticeButtonsHaveNoStandInSymbolAndThePrimaryIsFilled() {
        let content = IslandContentModel()
        present([Activity(id: "notice.readout.full", kind: .notice, lifetime: .ongoing,
                          glyph: ActivityGlyph(symbol: "menubar.rectangle"), readout: .none, title: "Menu bar full",
                          subtitle: "The readout moved to the Island.",
                          actions: [ActivityAction(id: "readout.full.choose", title: "Choose Fields…", symbol: "") {},
                                    ActivityAction(id: "readout.full.ok", title: "OK", symbol: "") {}])], in: content)
        content.noticeActionRole = { activity, action in
            activity == "notice.readout.full" && action == "readout.full.choose" ? .primary : .cancel
        }
        let actions = content.actions
        #expect(actions.map(\.title) == ["Choose Fields…", "OK"])
        #expect(actions.allSatisfy { $0.symbol == nil })
        #expect(actions.map(\.isFilled) == [true, false])
        // An activity's own symbol is kept.
        #expect(IslandQuickAction(id: "x", title: "Stop", symbol: "xmark") {}.symbol == "xmark")
    }

    /// V5: keep awake is one "Keep awake" button whose fill is its state, gone while keep awake
    /// shows as the primary or a tray row (they carry their own Stop).
    @Test func theKeepAwakeButtonLeavesWhileKeepAwakeShows() {
        let content = IslandContentModel()
        content.quickActions = [
            IslandQuickAction(id: IslandContentModel.keepAwakeID, title: "Keep awake", symbol: "cup.and.saucer", isOn: false) {},
            IslandQuickAction(id: "island.settings", title: "Settings", symbol: "slider.horizontal.3") {},
        ]
        #expect(content.actions.map(\.id) == [IslandContentModel.keepAwakeID, "island.settings"])
        #expect(content.actions.first?.isFilled == false)
        #expect(IslandQuickAction(id: "k", title: "Keep awake", symbol: nil, isOn: true) {}.isFilled)
        let keepAwake = Activity(id: IslandContentModel.keepAwakeID, kind: .keepAwake, lifetime: .ongoing,
                                 glyph: ActivityGlyph(symbol: "cup.and.saucer"), readout: .text("Awake"), title: "Keeping awake")
        present([keepAwake], in: content)
        #expect(content.actions.map(\.id) == ["island.settings"])
        let timer = Activity(id: "timer.running.tea", kind: .timer, lifetime: .ongoing, glyph: ActivityGlyph(symbol: "timer"),
                             readout: .text("4:12"), title: "Tea")
        present([keepAwake, timer], in: content)
        let shown = content.presentation.primary?.id == IslandContentModel.keepAwakeID
            || content.presentation.trayRows.contains { $0.id == IslandContentModel.keepAwakeID }
        #expect(shown)
        #expect(!content.actions.contains { $0.id == IslandContentModel.keepAwakeID })
    }

    /// V6: "Abhay's AirPods Pro" read "Abhay's" in the wing: the owner goes, and a name whose first
    /// word would still be cut shows the symbol alone. The pill keeps the whole name.
    @Test func aDeviceNameDropsItsOwnerInTheWings() {
        func route(_ name: String) -> IslandFace {
            IslandFace(Activity(id: "audio.route", kind: .audio, lifetime: .transient(seconds: 3),
                                glyph: ActivityGlyph(symbol: "headphones"), readout: .none, title: "Output", subtitle: name))
        }
        let airPods = route("Abhay\u{2019}s AirPods Pro")
        #expect(airPods.valueIsName)
        #expect(airPods.compactForWings().value == .text("AirPods"))
        #expect(airPods.compactForWings().pillValue == .text("Abhay\u{2019}s AirPods Pro"))
        #expect(route("Abhay's Bluetoothheadset").compactForWings().value == .none)
        #expect(IslandText.withoutOwner("Abhay's AirPods Pro") == "AirPods Pro")
        #expect(IslandText.withoutOwner("MacBook Pro Speakers") == "MacBook Pro Speakers")
        #expect(IslandText.withoutOwner("James' Beats") == "Beats")
        #expect(IslandText.withoutOwner("Abhay's") == "Abhay's")
        // A value that is not a name keeps the usual rule.
        #expect(IslandFace(symbol: "s", tone: .plain, value: .text("Bluetoothheadset"), title: "T").compactForWings().value
                == .text("Bluetoo…"))
    }

    /// V6 and the pill nit: the pill's label never repeats the value ("Keeping awake · Awake") and
    /// is left out when the two would not fit, so the value is never cut.
    @Test func thePillNeverRepeatsOrCutsTheValue() {
        #expect(IslandFace(symbol: "cup.and.saucer", tone: .plain, value: .text("Awake"), title: "Keeping awake").pillTitle() == nil)
        #expect(IslandFace(symbol: "timer", tone: .plain, value: .text("4:12"), title: "Tea").pillTitle() == "Tea")
        let long = IslandFace(Activity(id: "audio.route", kind: .audio, lifetime: .transient(seconds: 3),
                                       glyph: ActivityGlyph(symbol: "headphones"), readout: .none, title: "Output",
                                       subtitle: "Abhay's AirPods Pro Max in the living room")).compactForWings()
        #expect(long.pillTitle() == nil)
    }

    /// V7: under the battery face the readout line leaves out the battery's own fields; no line in
    /// a notice.
    @Test func theReadoutLineLeavesOutWhatTheBatteryFaceShows() {
        let content = IslandContentModel()
        var battery = IslandBatteryState()
        battery.percent = 68
        content.battery = battery
        content.fallbackText = "9.44W  44.0°C  68%"
        content.fallbackWithoutBattery = "44.0°C"
        #expect(content.expandedFace?.battery != nil)                   // idle: the battery face
        #expect(content.expandedReadout == "44.0°C")
        content.fallbackWithoutBattery = ""
        #expect(content.expandedReadout == nil)                          // nothing left to add
        content.fallbackWithoutBattery = nil
        #expect(content.expandedReadout == "9.44W  44.0°C  68%")         // not known: all of it
        content.fallbackText = "\u{2007}9.44W  44.0°C"
        #expect(content.expandedReadout == "9.44W  44.0°C")              // no figure-space padding
        present([Activity(id: "notice.saved", kind: .notice, lifetime: .ongoing, glyph: ActivityGlyph(symbol: "info.circle"),
                          readout: .none, title: "Saved", subtitle: "Saved to Downloads.")], in: content)
        #expect(content.expandedReadout == nil)
    }
}

/// V4: the expanded Island is as tall as the rows it draws: one layout sizes the shape and lays
/// out the view, every line counted once, the same 8 pt under the band for every face.
@MainActor @Suite struct IslandExpandedLayoutTests {
    static let message = "The readout moved to the Island. Hide a menu bar icon or choose fewer fields."

    var notice: IslandFace {
        var face = IslandFace(symbol: "menubar.rectangle", tone: .plain, value: .none, title: "Menu bar full",
                              subtitle: Self.message)
        face.isNotice = true
        return face
    }

    func makeLayout(_ face: IslandFace?, readout: Bool = false, actions: Bool = true) -> IslandExpandedLayout {
        IslandText.expandedLayout(face: face, readout: readout, trayRows: 0, actions: actions, topInset: 33,
                                  shapeWidth: 419, ear: 12)
    }

    @Test func aWrappedNoticeIsAsTallAsItsLines() {
        let notice = makeLayout(self.notice)
        let lines = IslandText.lines(Self.message, width: IslandExpandedLayout.messageWidth(shapeWidth: 419, ear: 12))
        #expect(lines == 2)
        let title = IslandText.lineHeight(IslandText.titleFont)
        let line = IslandText.lineHeight(IslandText.messageFont)
        #expect(notice.header == max(IslandConstants.expandedSymbolFrame, title + 2 + 2 * line))
        // No floor under a notice: 8 pt under the band, its rows, 14 pt at the bottom; nothing else.
        #expect(notice.height == (33 + 8 + notice.header + 6 + 26 + 14).rounded(.up))
        #expect(notice.isNotice)
        // Anything else keeps the minimum height.
        let timer = makeLayout(IslandFace(symbol: "timer", tone: .plain, value: .text("4:12"), title: "Tea"), actions: false)
        #expect(timer.height == IslandConstants.expandedMinHeight)
        #expect(timer.contentHeight < timer.height)
    }

    @Test func theViewIsExactlyAsTallAsItsLayout() {
        var battery = IslandBatteryState()
        battery.percent = 68
        battery.cycles = 87
        battery.health = 100
        let cases: [(IslandFace?, Bool, [IslandQuickAction])] = [
            (self.notice, false, [IslandQuickAction(id: "d", title: "Dismiss", symbol: nil) {}]),
            (IslandFace.battery(battery, title: "Battery"), true, [IslandQuickAction(id: "s", title: "Settings", symbol: "gear") {}]),
            (IslandFace(symbol: "speaker.wave.2.fill", tone: .plain, value: .text("62%"), level: 0.62, title: "Volume",
                        subtitle: "MacBook Air Speakers"), false, []),
            (nil, true, []),
        ]
        for (face, readout, actions) in cases {
            let layout = makeLayout(face, readout: readout, actions: !actions.isEmpty)
            let view = IslandExpandedContent(face: face, actions: actions, readout: readout ? "44.0°C" : nil, layout: layout,
                                             ear: 12, width: 419)
            let height = NSHostingView(rootView: view).fittingSize.height
            #expect(abs(height - layout.contentHeight) <= 0.5, "\(face?.title ?? "idle"): \(height) vs \(layout.contentHeight)")
        }
    }
}
