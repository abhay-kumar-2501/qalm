import AppKit
import Foundation
import QalmCore
import QalmRenderKit
import SwiftUI
import Testing
@testable import QalmIsland

/// P0 baseline renders of the menu bar readout (the Island's baseline comes from
/// `IslandSnapshotRenders`). The readout is an `NSStatusItem` title, which cannot be captured
/// offscreen, so the real attributed title from `ReadoutFormatter` and `ReadoutStyle` (and the
/// real `ReadoutRing` image) is drawn in a strip of menu bar. Runs only under
/// `scripts/render.sh --baseline`.
@MainActor @Suite(.enabled(if: Render.baselineEnabled), .serialized)
struct BaselineRenders {
    let descriptors = defaultDescriptors()
    let size = CGSize(width: 420, height: 24)

    func runs(_ values: [String: Double], level: ReadoutLadder.Level) -> [ReadoutRun] {
        ReadoutFormatter.output(fields: ReadoutDefaults.fields(available: Set(descriptors.keys)), descriptors: descriptors,
                                values: Dictionary(uniqueKeysWithValues: values.map { (MetricID($0.key), MetricValue.number($0.value)) }),
                                isCharging: false, compact: false, colorByState: true, level: level).runs
    }

    struct Strip: View {
        let title: NSAttributedString?
        let ring: NSImage?
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            HStack(spacing: 14) {
                Spacer()
                if let ring { Image(nsImage: ring).renderingMode(.template) }
                if let title {
                    Text((try? AttributedString(title, including: \.appKit)) ?? AttributedString(title.string)).foregroundStyle(scheme == .dark ? .white : .black)
                }
                Image(systemName: "smallcircle.filled.circle").font(.system(size: 15))
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
                Text("Tue 1 Dec 14:06").font(.system(size: 13))
            }
            .foregroundStyle(scheme == .dark ? .white : .black)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(scheme == .dark ? Color.black.opacity(0.35) : Color.white.opacity(0.55))
        }
    }

    @Test func readout() throws {
        let calm: [String: Double] = ["power.systemLoad": 7.5, "battery.power": 21.6, "thermal.soc.max": 41, "battery.percent": 82]
        let hot: [String: Double] = ["power.systemLoad": 64, "battery.power": 38.2, "thermal.soc.max": 96, "battery.percent": 12]
        let cases: [(String, [ReadoutRun]?, Bool)] = [
            ("full", runs(calm, level: .full), false),
            ("compact", runs(calm, level: .compact), false),
            ("glyph", nil, true),
            ("caution", runs(hot, level: .full), false),
        ]
        for (state, runs, ring) in cases {
            let strip = Strip(title: runs.map { ReadoutStyle.attributedTitle($0, colorByState: true) },
                              ring: ring ? ReadoutRing.image(fraction: 0.62) : nil)
            try Render.baseline(strip, id: .readout, state: state, size: size, frame: .bare, margin: 8, minColours: 8)
        }
    }
}
