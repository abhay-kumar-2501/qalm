import AppKit
import QalmCore
import SwiftUI
import Testing
@testable import QalmWindows

@Suite struct PlacementTileTests {
    @Test func gridIsFiveByThreeInSpecOrder() {
        #expect(PlacementTiles.grid.count == 3)
        #expect(PlacementTiles.grid.allSatisfy { $0.count == 5 })
        #expect(PlacementTiles.all.first == .snap(.leftHalf))
        #expect(PlacementTiles.grid[0][4] == .snap(.maximize))
        #expect(PlacementTiles.grid[1][4] == .snap(.center))
        #expect(PlacementTiles.grid[2][3] == .restore)
        #expect(PlacementTiles.grid[2][4] == .snap(.nextDisplay))
        #expect(Set(PlacementTiles.all).count == 15)
        // Every placement except "previous display" (P, keys only) has a tile.
        let tiled = Set(PlacementTiles.all.compactMap { if case .snap(let a) = $0 { return a } else { return nil } })
        #expect(tiled == Set(SnapAction.allCases).subtracting([.previousDisplay]))
    }

    /// Tiles can never disagree with behaviour: their fractions are SnapGeometry's own frames.
    @Test func tileFractionsEqualSnapGeometry() throws {
        let reference = PlacementTiles.reference
        for kind in PlacementTiles.all {
            guard case .snap(let action) = kind, action.displayOffset == nil else {
                #expect(PlacementTiles.fraction(kind) == nil)
                #expect(PlacementTiles.symbol(kind) != nil)
                continue
            }
            let unit = try #require(PlacementTiles.fraction(kind))
            let expected = SnapGeometry.frame(for: action, step: 0, window: PlacementTiles.defaultWindow, visible: reference)
            #expect(unit == MiniScreenSpec.unitRect(expected, in: reference), "\(action)")
            // And on every real display of the MVP layouts, within a point of the real placement.
            for (name, screens) in Layouts.all {
                for screen in ScreenGeometry.axScreens(screens) where screen.visibleFrame.width > screen.visibleFrame.height {
                    let visible = screen.visibleFrame
                    let real = SnapGeometry.frame(for: action, step: 0, window: rect(0, 0, 792, 576), visible: visible)
                    let scaled = MiniScreenSpec.place(unit, in: visible.size)
                    if action == .center { continue }   // centre keeps the window's own size
                    #expect(abs(scaled.minX - (real.minX - visible.minX)) <= 1, "\(name) \(action)")
                    #expect(abs(scaled.width - real.width) <= 1, "\(name) \(action)")
                    #expect(abs(scaled.minY - (real.minY - visible.minY)) <= 1, "\(name) \(action)")
                    #expect(abs(scaled.height - real.height) <= 1, "\(name) \(action)")
                }
            }
        }
    }

    @Test func knownFractions() {
        #expect(PlacementTiles.fraction(.snap(.leftHalf)) == CGRect(x: 0, y: 0, width: 0.5, height: 1))
        #expect(PlacementTiles.fraction(.snap(.bottomRight)) == CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
        #expect(PlacementTiles.fraction(.snap(.lastThird)) == CGRect(x: 2.0 / 3, y: 0, width: 1.0 / 3, height: 1))
        #expect(PlacementTiles.fraction(.snap(.maximize)) == CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(PlacementTiles.fraction(.snap(.center)) == CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6))
    }

    /// The letter on a tile is the key that does what the tile does.
    @Test func keyLabelsMatchThePickerKeyMap() {
        for kind in PlacementTiles.all {
            let label = PlacementTiles.keyLabel(kind)
            let key: PickerKey
            switch label {
            case "←": key = .left
            case "→": key = .right
            case "↑": key = .up
            case "↓": key = .down
            default: key = .character(label.lowercased())
            }
            #expect(SnapPickerModel.action(for: key) == .command(kind.command), "\(kind)")
        }
    }

    @MainActor @Test func tileRendersWithAccessibility() {
        let tile = PlacementTile(kind: .snap(.topLeft))
        let renderer = ImageRenderer(content: tile)
        #expect(renderer.nsImage != nil)
        #expect(PlacementTileKind.snap(.topLeft).title == "Top Left Quarter")
        #expect(PlacementTileKind.restore.command == .restore)
    }
}
