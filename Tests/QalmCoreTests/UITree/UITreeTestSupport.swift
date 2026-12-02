import Foundation
@testable import QalmCore

/// Fixture folder of the UI-tree tests (excluded from the target, read by path).
let uiTreeFixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

func fixture(_ name: String) throws -> Data { try Data(contentsOf: uiTreeFixtures.appendingPathComponent(name)) }

/// A raw node whose key is `role|name` unless given.
func raw(_ id: String, _ parent: String?, _ role: String, _ name: String = "", value: String? = nil,
         flags: [String] = [], key: String? = nil) -> RawUINode {
    RawUINode(id: SourceIdentity(id), parent: parent.map { SourceIdentity($0) }, role: role, name: name, value: value,
              flags: flags, key: key ?? "\(role)|\(name)")
}

/// The digest a fake source reports for a node: what a confirmation binds to.
func digest(_ n: RawUINode) -> String { "\(n.role)|\(n.name)|\(n.flags.contains("disabled") ? "off" : "on")" }

/// Deterministic generator for the property tests.
struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
