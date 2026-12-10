import AppKit
import Observation
import QalmCore
import SwiftUI

/// The Island's local tokens: pure black, white and secondary white, SF Pro with monospaced digits.
enum IslandStyle {
    static let fill = Color.black
    static let primary = Color.white
    static let secondary = Color.white.opacity(0.6)
    static let track = Color.white.opacity(0.22)
    static let symbolBackground = Color.white.opacity(0.12)

    static func color(_ tone: IslandTone) -> Color {
        switch tone {
        case .plain: primary
        case .caution: .orange
        case .warning: .red
        case .camera: .green
        }
    }

    /// The wing face: SF Pro medium, monospaced digits (what `IslandText` measures).
    static func valueFont(_ size: CGFloat = IslandConstants.wingFontSize) -> Font {
        .system(size: size, weight: .medium).monospacedDigit()
    }

    /// Volume and brightness in the wings: a cool teal-cyan, clear on the black shape in both
    /// appearances (the Island is always dark), for the value and its level bar.
    static let levelTint = Color(.sRGB, red: 0.38, green: 0.86, blue: 0.92)

    /// The levels' value face: SF Pro Rounded semibold with monospaced digits, so a held key rolls
    /// the digits without the text jittering (what `IslandText.levelFont` measures).
    static func levelFont(_ size: CGFloat = IslandConstants.wingFontSize) -> Font {
        .system(size: size, weight: .semibold, design: .rounded).monospacedDigit()
    }
}

/// An activity's SF Symbol, white unless its meaning has a color, with a ring when it carries progress.
struct IslandSymbolView: View {
    let face: IslandFace
    var size: CGFloat = IslandConstants.wingFontSize

    /// The square an SF Symbol or an app icon is drawn in at `size`.
    nonisolated static func side(_ size: CGFloat) -> CGFloat { size + 5 }

    /// Height of the battery glyph at `size`.
    nonisolated static func batteryHeight(_ size: CGFloat) -> CGFloat { max(9, size * 0.92) }

    /// The music cover's square at `size`: at the wing size and up, the glyph's square plus 4 pt
    /// (22 pt in the wings, nearly the notch row's height less its padding), so the album art
    /// reads as a cover; smaller sizes (the tight wing, tray rows) keep the glyph's square.
    nonisolated static func coverSide(_ size: CGFloat) -> CGFloat {
        size >= IslandConstants.wingFontSize ? side(size) + 4 : side(size)
    }

    /// The width this view takes at `size`: the one number the wing planner budgets and the wing
    /// frames the symbol at (V1), so what is drawn never outgrows the wing it was planned for.
    /// `music`: a music face with a cover (`IslandFace.showsCover`), drawn as its cover (or its icon at the cover's size), whether
    /// or not the cover is known yet, so the wings never resize when it arrives.
    nonisolated static func width(battery: Bool, music: Bool = false, size: CGFloat = IslandConstants.wingFontSize) -> CGFloat {
        if battery { return IslandBatteryGlyph.width(height: batteryHeight(size)) }
        return music ? coverSide(size) : side(size)
    }

    @Environment(\.islandNowPlaying) private var nowPlaying

    var body: some View {
        if let battery = face.battery {
            IslandBatteryGlyph(state: battery, height: Self.batteryHeight(size), entrance: face.batteryEntrance)
        } else if face.showsCover, let key = face.mediaKey,
                  case let detail = nowPlaying?.detail(for: key), case let app = detail?.bundleID ?? face.appBundleID ?? key,
                  IslandMusicCover.canDraw(bundleID: app, art: detail?.art) {
            // The app's icon until a cover is known: for web audio, the browser the system names.
            IslandMusicCover(bundleID: app, art: detail?.art, side: Self.coverSide(size))
        } else if let bundleID = face.appBundleID, IslandAppIcon.state(for: bundleID).isLoading {
            IslandIconPlaceholder(side: face.showsCover ? Self.coverSide(size) : Self.side(size))
        } else if let bundleID = face.appBundleID, let icon = IslandAppIcon.image(for: bundleID) {
            appIcon(icon)
        } else if let id = face.privacyActivityID, IslandAppPresence.iconState(forActivityID: id)?.isLoading == true {
            // The app's icon is on its way from the off-main lookup: its own size, so nothing shifts.
            IslandIconPlaceholder(side: Self.side(size))
        } else if let id = face.privacyActivityID, let icon = IslandAppPresence.icon(forActivityID: id) {
            appIcon(icon)
        } else if let id = face.privacyActivityID, let identity = IslandAppPresence.identity(forActivityID: id),
                  !identity.isSystem {
            // A known app with no icon to draw: the generic app symbol, not the mic.
            Image(systemName: IslandAppIdentity.fallbackSymbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(IslandStyle.primary)
                .frame(width: Self.side(size), height: Self.side(size))
                .accessibilityHidden(true)
        } else {
            symbol
        }
    }

    private func appIcon(_ icon: NSImage) -> some View {
        IslandAppIconImage(icon: icon, side: Self.side(size))
    }

    private var symbol: some View {
        ZStack {
            if let progress = face.progress {
                Circle().stroke(IslandStyle.track, lineWidth: 1.5)
                Circle()
                    .trim(from: 0, to: min(max(progress, 0), 1))
                    .stroke(IslandStyle.color(face.tone), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: face.symbol)
                    .font(.system(size: size * 0.62, weight: .bold))
                    .foregroundStyle(IslandStyle.color(face.tone))
            } else {
                Image(systemName: face.symbol)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(IslandStyle.color(face.tone))
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .frame(width: Self.side(size), height: Self.side(size))
        .accessibilityHidden(true)
    }
}

/// A face's value: text (rolling digits), or a countdown or stopwatch the system updates without
/// an app timer.
struct IslandValueView: View {
    let value: IslandFace.Value
    var size: CGFloat = IslandConstants.wingFontSize
    var color: Color = IslandStyle.primary
    /// The levels' face (`IslandStyle.levelFont`) instead of the usual one.
    var rounded = false
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        Group {
            switch value {
            case .none:
                EmptyView()
            case .text(let text):
                // A value that changes in place (volume, brightness) rolls its digits on the shared spring.
                Text(text)
                    .contentTransition(rendering.accessibility.reduceMotion ? .identity : .numericText())
                    .animation(IslandMotion.value(reduceMotion: rendering.accessibility.reduceMotion), value: text)
            case .countdown(let until):
                Text(timerInterval: min(Date(), until)...until, countsDown: true)
            case .stopwatch(let since):
                // A call's or recording's elapsed time, ticking on its own (no per-second redraw of the face).
                Text(timerInterval: min(since, Date())...Date.distantFuture, countsDown: false)
            }
        }
        .font(rounded ? IslandStyle.levelFont(size) : IslandStyle.valueFont(size))
        .foregroundStyle(color)
        .lineLimit(1)
        .truncationMode(.tail)
    }
}

/// A thin level bar, like the system's volume and brightness readouts. It fills the width it is given.
struct IslandLevelBar: View {
    let level: Double
    var height: CGFloat = 4
    /// What VoiceOver calls it ("Volume"), read with its value ("45 percent").
    var label = "Level"
    var tint: Color = IslandStyle.primary
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        let fraction = min(max(level, 0), 1)
        Capsule()
            .fill(IslandStyle.track)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(tint)
                        .frame(width: max(height, proxy.size.width * fraction))
                        .opacity(fraction > 0 ? 1 : 0)
                }
            }
            // Rapid key repeats move the bar in place on the shared spring: it never jumps.
            .animation(IslandMotion.value(reduceMotion: rendering.accessibility.reduceMotion), value: fraction)
            .frame(height: height)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }
}

/// A 5 pt dot for the mic or camera while another activity is the primary (6.4 rule 4).
struct IslandBadgeDot: View {
    let tone: IslandTone
    var body: some View {
        Circle().fill(IslandStyle.color(tone)).frame(width: 5, height: 5).accessibilityHidden(true)
    }
}

/// Content fades in from an 8 pt blur shortly after the shape starts, and fades out quickly
/// before it closes. Reduce Motion: a plain cross-fade.
extension View {
    /// The shared glyph morph between the collapsed and expanded Island; nothing when there is no
    /// namespace (a view measured or rendered on its own).
    @ViewBuilder func islandGlyph(_ namespace: Namespace.ID?) -> some View {
        if let namespace { matchedGeometryEffect(id: "glyph", in: namespace) } else { self }
    }

    /// The root environment of every Island surface: the HUD rendering state (Reduce Motion), and
    /// a pinned dark color scheme so it merges with the notch whatever the system appearance.
    func islandEnvironment(_ hud: HUDEnvironment) -> some View {
        hudEnvironment(hud).environment(\.colorScheme, .dark)
    }
}

/// An app icon drawn in a square of `side` (the placeholder's size, so the swap never shifts).
struct IslandAppIconImage: View {
    let icon: NSImage
    let side: CGFloat

    var body: some View {
        Image(nsImage: icon)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}

/// App icons for the Island (the app playing audio): one LaunchServices seam (`resolver`) that
/// never runs on the main thread, and a small LRU cache by bundle ID or, for an app known by its
/// bundle path (a key starting with "/"), by that path (a miss is cached too, so an
/// app that is not installed is looked up once). `image(for:)` is a plain cache read: on a miss it
/// starts the lookup and says "loading"; views draw `IslandIconPlaceholder` (the icon's own size,
/// so nothing shifts) until the result is published through `updates`, which views that read an
/// icon observe.
@MainActor enum IslandAppIcon {
    static let capacity = 32
    /// Keys the Island is showing or about to show (`IslandAppPresence`): never evicted while pinned,
    /// so browsing many apps cannot blank the icon of a mic or call app that is on screen.
    static var pinned: Set<String> = []

    /// What a lookup found (NSImage is read-only here once resolved).
    struct Resolved: @unchecked Sendable { var image: NSImage? }
    enum State {
        case loading
        case found(NSImage)
        /// Looked up; there is no such app (draw the generic symbol).
        case missing

        var isLoading: Bool { if case .loading = self { true } else { false } }
    }

    /// Bumped whenever an icon arrives; a view that read `state(for:)` redraws.
    @Observable @MainActor final class Updates {
        fileprivate(set) var version = 0
    }
    static let updates = Updates()

    /// Bundle ID (or bundle path, starting with "/") to icon; the live one asks LaunchServices
    /// through NSWorkspace. Tests replace it.
    nonisolated(unsafe) static var resolver: @Sendable (String) -> Resolved = { bundleID in
        if bundleID.hasPrefix("/") { return Resolved(image: NSWorkspace.shared.icon(forFile: bundleID)) }
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        return Resolved(image: icon)
    }
    /// Runs a lookup away from the main thread and hands the result back on it. Tests replace it.
    static var runner: (@escaping @Sendable () -> Resolved, @escaping @MainActor (Resolved) -> Void) -> Void = { work, done in
        lookupQueue.async {
            let result = work()
            Task { @MainActor in done(result) }
        }
    }

    /// One background thread for every lookup: LaunchServices can be slow, and a burst of
    /// unknown apps must never take the shared thread pool from the rest of the app.
    private nonisolated static let lookupQueue = DispatchQueue(label: "qalm.island.app-icons", qos: .utility)

    private static var cache: [String: NSImage?] = [:]
    private static var order: [String] = []
    private static var pending: Set<String> = []

    /// Never resolves on the calling thread: a miss starts an off-main lookup and reads `.loading`.
    static func state(for bundleID: String) -> State {
        _ = updates.version                                  // observation: redraw when an icon arrives
        if let hit = cache[bundleID] {
            if let index = order.firstIndex(of: bundleID), index != order.count - 1 {
                order.append(order.remove(at: index))        // most recently used
            }
            return hit.map(State.found) ?? .missing
        }
        prefetch(bundleID)
        return .loading
    }

    /// The cached icon, or nil while loading or when there is no such app.
    static func image(for bundleID: String) -> NSImage? {
        if case .found(let image) = state(for: bundleID) { return image }
        return nil
    }

    /// Resolves `bundleID` off the main thread, once; nothing when it is cached or already on its way.
    static func prefetch(_ bundleID: String) {
        guard !cache.keys.contains(bundleID), pending.insert(bundleID).inserted else { return }
        let resolve = resolver
        runner({ resolve(bundleID) }) { result in
            pending.remove(bundleID)
            if !cache.keys.contains(bundleID) { store(bundleID, result.image) }
            updates.version += 1
        }
    }

    /// Prefetches the icon of every app that launches or comes to the front, so it is ready before
    /// a face asks. One observer pair; release the token to remove them.
    static func observeLaunches(center: NotificationCenter = NSWorkspace.shared.notificationCenter) -> ObservationToken {
        let names: [Notification.Name] = [NSWorkspace.didLaunchApplicationNotification,
                                          NSWorkspace.didActivateApplicationNotification]
        let tokens = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { note in
                let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                MainActor.assumeIsolated { if let id { prefetch(id) } }
            }
        }
        let box = ObserverBox(tokens)
        return ObservationToken { box.tokens.forEach { center.removeObserver($0) } }
    }

    /// Empties the cache (tests).
    static func reset() {
        cache.removeAll()
        order.removeAll()
        pending.removeAll()
    }

    static var cachedCount: Int { cache.count }

    private static func store(_ bundleID: String, _ icon: NSImage?) {
        cache[bundleID] = .some(icon)
        order.append(bundleID)
        if order.count > capacity {
            let victim = order.firstIndex { !pinned.contains($0) } ?? 0
            cache.removeValue(forKey: order.remove(at: victim))
        }
    }
}

/// Notification observers, held until the token that owns them is released.
private final class ObserverBox: @unchecked Sendable {
    let tokens: [any NSObjectProtocol]
    init(_ tokens: [any NSObjectProtocol]) { self.tokens = tokens }
}

/// What an icon's place shows until the icon is ready: a quiet tile of exactly the icon's size, so
/// the wing never shifts when it arrives.
struct IslandIconPlaceholder: View {
    let side: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: (side * 0.23).rounded(), style: .continuous)
            .fill(Color.white.opacity(0.12))
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}
