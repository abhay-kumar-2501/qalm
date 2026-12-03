import Foundation

/// Which themes and variants each surface and state is rendered in (PRD 10.4), and the file each
/// one lands in. `Render.png` and the manifest both use this, so they cannot disagree.
public enum RenderMatrix {
    /// The built-in theme ids. P1 adds `ThemeRegistry.builtInIDs` to `QalmCore`; this list must
    /// match it (the render kit switches to it once it exists).
    public static let builtInThemes = ["ion", "sage", "system"]

    /// The default theme for renders that use only one (`QALM_RENDER_DEFAULT_THEME`, else `ion`
    /// until the owner picks the default in P6).
    public static var defaultTheme: String {
        ProcessInfo.processInfo.environment["QALM_RENDER_DEFAULT_THEME"].flatMap { $0.isEmpty ? nil : $0 } ?? "ion"
    }

    public struct Entry: Hashable, Sendable {
        public let theme: String
        public let variant: Variant
        public let path: String
    }

    /// `<theme>/<id>/<id>-<state>-<variant>.png`, relative to the output root.
    public static func path(theme: String, id: SurfaceID, state: String, variant: Variant) -> String {
        "\(theme)/\(id.rawValue)/\(id.rawValue)-\(state)-\(variant.rawValue).png"
    }

    /// The themes a state is rendered in when the caller does not say.
    public static func themes(_ id: SurfaceID, state: String) -> [String] {
        if id == .kit || id == .desktopLens || id.reviewStates.contains(state) { return builtInThemes }
        return [defaultTheme]
    }

    /// The variants a state is rendered in when the caller does not say.
    public static func variants(_ id: SurfaceID, state: String) -> Set<Variant> {
        switch id {
        case .kit: return [.dark, .light, .increaseContrast]
        case .desktopLens: return [.dark, .light, .reduceTransparency]
        default:
            if id.tag == .full && state == id.mainState { return Set(Variant.allCases) }
            return [.dark, .light]
        }
    }

    /// Every file for one state, after the `QALM_RENDER_THEMES` and `QALM_RENDER_VARIANTS` filters.
    public static func entries(_ id: SurfaceID, state: String, themes: [String]? = nil,
                               variants: Set<Variant>? = nil) -> [Entry] {
        let themeFilter = Render.list("QALM_RENDER_THEMES")
        let variantFilter = Render.list("QALM_RENDER_VARIANTS")
        let chosenThemes = (themes ?? self.themes(id, state: state)).filter { themeFilter?.contains($0) ?? true }
        let chosenVariants = variants ?? self.variants(id, state: state)
        var out: [Entry] = []
        for theme in chosenThemes {
            for variant in Variant.allCases where chosenVariants.contains(variant) {
                guard variantFilter?.contains(variant.rawValue) ?? true else { continue }
                out.append(Entry(theme: theme, variant: variant, path: path(theme: theme, id: id, state: state, variant: variant)))
            }
        }
        return out
    }
}

/// Render completeness, two mechanisms (PRD 10.2): each test target's `RenderCompletenessTests`
/// checks its registration list against the surfaces it owns (always on, pure data), and the
/// render run compares the output folder with the expected file list those tests write.
public enum RenderCompleteness {
    /// Problems with one target's registration list: surfaces owned by another target, empty
    /// state lists, and required states missing for surfaces in `enforced` (a surface is enforced
    /// once its phase has landed). An empty result means the list is complete.
    public static func problems(target: String, registered: [SurfaceID: [String]],
                                enforced: Set<SurfaceID> = []) -> [String] {
        var out: [String] = []
        for (id, states) in registered.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            if id.owner != target { out.append("\(id.rawValue) is owned by \(id.owner), not \(target)") }
            if states.isEmpty { out.append("\(id.rawValue) is registered with no states") }
            if Set(states).count != states.count { out.append("\(id.rawValue) lists a state twice") }
        }
        for id in enforced.sorted(by: { $0.rawValue < $1.rawValue }) {
            if id.owner != target { out.append("\(id.rawValue) is enforced in \(target) but owned by \(id.owner)") }
            let have = Set(registered[id] ?? [])
            for state in id.requiredStates where !have.contains(state) {
                out.append("\(id.rawValue): required state \(state) is not registered")
            }
        }
        return out
    }

    /// The files a registration list must produce in a render run.
    public static func expectedFiles(_ registered: [SurfaceID: [String]]) -> [String] {
        registered.flatMap { id, states in
            Render.wants(id) ? states.flatMap { RenderMatrix.entries(id, state: $0).map(\.path) } : []
        }.sorted()
    }

    /// Writes `expectedFiles` to `$QALM_RENDER_MANIFEST/<target>.txt` during a render run; a
    /// no-op otherwise. Call it from `RenderCompletenessTests`.
    public static func writeManifest(target: String, registered: [SurfaceID: [String]]) throws {
        guard Render.isEnabled, let dir = ProcessInfo.processInfo.environment["QALM_RENDER_MANIFEST"], !dir.isEmpty
        else { return }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = expectedFiles(registered).joined(separator: "\n")
        try (text.isEmpty ? "" : text + "\n").write(to: folder.appendingPathComponent("\(target).txt"),
                                                   atomically: true, encoding: .utf8)
    }

    /// The manifest check run by `scripts/render.sh` after the render pass: every expected file
    /// listed in the manifest folder exists under `root`; with `baseline`, every surface whose
    /// baseline is expected has at least one PNG under `root/baseline/<id>/` (respecting
    /// `QALM_RENDER_ONLY`). With `since` (the run's start), a file written before it counts as
    /// missing, so PNGs left from an earlier run cannot satisfy the check. One line per problem.
    public static func missing(root: URL, manifest: URL?, baseline: Bool, since: Date? = nil) -> [String] {
        var out: [String] = []
        let fm = FileManager.default
        func state(_ url: URL) -> String? {
            guard let attributes = try? fm.attributesOfItem(atPath: url.path) else { return "missing" }
            if let since, let modified = attributes[.modificationDate] as? Date, modified < since { return "stale" }
            return nil
        }
        if let manifest, let names = try? fm.contentsOfDirectory(atPath: manifest.path) {
            for name in names.sorted() where name.hasSuffix(".txt") {
                let text = (try? String(contentsOf: manifest.appendingPathComponent(name), encoding: .utf8)) ?? ""
                for line in text.split(separator: "\n") {
                    if let problem = state(root.appendingPathComponent(String(line))) {
                        out.append("\(problem) \(line) (registered in \(name.dropLast(4)))")
                    }
                }
            }
        }
        if baseline {
            for id in SurfaceID.allCases where id.baseline == .expected && Render.wants(id) {
                let dir = root.appendingPathComponent("baseline/\(id.rawValue)")
                let fresh = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
                    .filter { $0.hasSuffix(".png") && state(dir.appendingPathComponent($0)) == nil }
                if fresh.isEmpty { out.append("missing baseline for \(id.rawValue) (owner \(id.owner)), none written this run") }
            }
        }
        return out
    }

    /// The run's start from `QALM_RENDER_STARTED` (seconds since 1970, set by render.sh).
    public static var runStart: Date? {
        ProcessInfo.processInfo.environment["QALM_RENDER_STARTED"].flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) }
    }
}
