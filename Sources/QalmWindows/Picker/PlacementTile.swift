import QalmCore
import SwiftUI

/// One tile of the snap picker's 5 × 3 grid (design spec 4.3).
enum PlacementTileKind: Equatable, Sendable, Hashable {
    case snap(SnapAction)
    case restore

    var command: WindowCommand {
        switch self {
        case .snap(let action): return .snap(action)
        case .restore: return .restore
        }
    }

    var title: String {
        switch self {
        case .snap(let action): return action.title
        case .restore: return "Restore"
        }
    }
}

enum PlacementTiles {
    /// Grid order: left ½, right ½, top ½, bottom ½, maximise / four quarters, centre / three
    /// thirds, restore, next display.
    static let grid: [[PlacementTileKind]] = [
        [.snap(.leftHalf), .snap(.rightHalf), .snap(.topHalf), .snap(.bottomHalf), .snap(.maximize)],
        [.snap(.topLeft), .snap(.topRight), .snap(.bottomLeft), .snap(.bottomRight), .snap(.center)],
        [.snap(.firstThird), .snap(.centerThird), .snap(.lastThird), .restore, .snap(.nextDisplay)],
    ]

    static var all: [PlacementTileKind] { grid.flatMap { $0 } }

    /// A landscape reference display that divides exactly by 2 and 3, so `SnapGeometry`'s whole-
    /// point rounding leaves the fractions exact.
    static let reference = CGRect(x: 0, y: 0, width: 1320, height: 960)
    /// The window size used for the centre tile and the ghost when no window frame is known.
    static let defaultWindow = CGRect(x: 0, y: 0, width: 792, height: 576)

    /// The key letter drawn in the tile's corner.
    static func keyLabel(_ kind: PlacementTileKind) -> String {
        switch kind {
        case .restore: return "R"
        case .snap(let action):
            switch action {
            case .leftHalf: return "←"
            case .rightHalf: return "→"
            case .topHalf: return "↑"
            case .bottomHalf: return "↓"
            case .maximize: return "M"
            case .topLeft: return "U"
            case .topRight: return "I"
            case .bottomLeft: return "J"
            case .bottomRight: return "K"
            case .center: return "C"
            case .firstThird: return "D"
            case .centerThird: return "F"
            case .lastThird: return "G"
            case .nextDisplay: return "N"
            case .previousDisplay: return "P"
            }
        }
    }

    /// The tile's placement as a unit rect of a display's visible area (top-left origin), from
    /// `SnapGeometry` itself so a tile can never disagree with what the key does. nil for the
    /// tiles drawn as a symbol (restore, displays).
    static func fraction(_ kind: PlacementTileKind, window: CGRect? = nil) -> CGRect? {
        guard case .snap(let action) = kind, action.displayOffset == nil else { return nil }
        let w = window ?? defaultWindow
        let frame = SnapGeometry.frame(for: action, step: 0, window: w, visible: reference)
        return MiniScreenSpec.unitRect(frame, in: reference)
    }

    /// SF Symbol for the tiles without a fraction.
    static func symbol(_ kind: PlacementTileKind) -> String? {
        switch kind {
        case .restore: return "arrow.uturn.backward"
        case .snap(let action) where action.displayOffset != nil: return "display.2"
        default: return nil
        }
    }
}

/// 44 × 32 mini display with the placement filled, its key letter in the corner.
struct PlacementTile: View {
    static let size = CGSize(width: 44, height: 32)

    let kind: PlacementTileKind
    var enabled = true
    var highlighted = false
    var onHover: (Bool) -> Void = { _ in }
    var onPick: () -> Void = {}

    var body: some View {
        Button(action: onPick) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(highlighted ? 0.14 : 0.07))
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(highlighted ? Color.accentColor : Color.primary.opacity(0.18),
                                  lineWidth: highlighted ? 1.5 : 0.5)
                if let unit = PlacementTiles.fraction(kind) {
                    GeometryReader { proxy in
                        let inner = CGRect(origin: .zero, size: proxy.size).insetBy(dx: 4, dy: 4)
                        let rect = CGRect(x: inner.minX + unit.minX * inner.width, y: inner.minY + unit.minY * inner.height,
                                          width: unit.width * inner.width, height: unit.height * inner.height)
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Color.accentColor.opacity(enabled ? 0.85 : 0.3))
                            .frame(width: max(rect.width - 1, 1), height: max(rect.height - 1, 1))
                            .position(x: rect.midX, y: rect.midY)
                    }
                } else if let symbol = PlacementTiles.symbol(kind) {
                    Image(systemName: symbol)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                // The key letter sits on a small patch of the panel colour so it stays legible over
                // a placement that fills the corner.
                Text(PlacementTiles.keyLabel(kind))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 2)
                    .background(RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor).opacity(0.9)))
                    .padding(.leading, 2)
                    .padding(.top, 2)
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .onHover(perform: onHover)
        .accessibilityLabel(kind.title)
        .accessibilityValue("Key \(PlacementTiles.keyLabel(kind))")
        .help("\(kind.title) (\(PlacementTiles.keyLabel(kind)))")
    }
}
