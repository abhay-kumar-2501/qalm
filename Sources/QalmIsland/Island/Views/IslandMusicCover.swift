import AppKit
import SwiftUI

/// The music face's leading piece: the current track's album cover, a small rounded square with
/// continuous corners, when an adapter knows it; otherwise the playing app's icon at the same
/// size (so the wings never resize when the cover arrives). A new track cross-fades the cover on
/// the shared `IslandMotion` timing. Decorative: VoiceOver reads the track on the bars instead.
struct IslandMusicCover: View {
    let bundleID: String
    let art: IslandAlbumArt?
    let side: CGFloat
    @Environment(\.hudRendering) private var rendering

    /// Corner radius for a cover of `side`: about the proportion of an album tile in Music. Pure.
    nonisolated static func cornerRadius(_ side: CGFloat) -> CGFloat { (side * 0.23).rounded() }

    /// Something to draw: the cover, or the app's icon.
    static func canDraw(bundleID: String, art: IslandAlbumArt?) -> Bool {
        art != nil || IslandAppIcon.image(for: bundleID) != nil
    }

    var body: some View {
        let swap = IslandCoverSwap.of(reduceMotion: rendering.accessibility.reduceMotion)
        ZStack {
            if let art {
                Image(decorative: art.image, scale: 2)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius(side), style: .continuous))
                    .id(IslandCoverSwap.identity(art: art))
                    .transition(.opacity)
            } else if let icon = IslandAppIcon.image(for: bundleID) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: side, height: side)
                    .id(IslandCoverSwap.identity(art: nil))
                    .transition(.opacity)
            }
        }
        .frame(width: side, height: side)
        .animation(.easeInOut(duration: swap.duration), value: IslandCoverSwap.identity(art: art))
        .accessibilityHidden(true)
    }
}

/// How the cover changes, as plain values (tests): every change of identity (a new track's
/// cover, the cover arriving, the icon coming back) is one cross-fade of `IslandMotion.crossFade`,
/// with or without Reduce Motion (a cross-fade is already the reduced form: nothing moves).
struct IslandCoverSwap: Sendable, Equatable {
    var duration: Double

    static func of(reduceMotion: Bool) -> IslandCoverSwap { IslandCoverSwap(duration: IslandMotion.crossFade) }

    /// The identity the cross-fade keys on: the cover's key, or the icon.
    static func identity(art: IslandAlbumArt?) -> String { art.map { "art." + $0.key } ?? "icon" }

    /// Whether going from `old` to `new` cross-fades.
    static func crossFades(from old: IslandAlbumArt?, to new: IslandAlbumArt?) -> Bool {
        identity(art: old) != identity(art: new)
    }
}
