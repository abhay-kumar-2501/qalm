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
        #expect(narrow.left == IslandConstants.symbolWidth)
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
