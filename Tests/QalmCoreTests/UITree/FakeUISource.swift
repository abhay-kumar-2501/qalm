import Foundation
@testable import QalmCore

/// A JSON-backed `PerceptionSource & ActionDriver`. A script file names trees and transitions
/// ("<identity> <action>" → tree name); `perform` records the call and moves to the next tree.
actor FakeUISource: PerceptionSource, ActionDriver {
    struct Script: Decodable {
        var start: String
        var trees: [String: RawTree]
        var transitions: [String: String]
    }

    nonisolated let kind = "fake"
    private var trees: [String: RawTree] = [:]
    private var transitions: [String: String] = [:]
    private(set) var tree: RawTree
    private(set) var performed: [String] = []
    private(set) var walks = 0, settles = 0
    /// While set, each walk waits for `release()` (to test that a session runs calls one at a time).
    private var holding = false
    private var held: [CheckedContinuation<Void, Never>] = []
    /// When set, `facts` throws it (an error other than "gone").
    private var factsError: UITreeError?
    func failFacts(_ error: UITreeError?) { factsError = error }

    init(_ tree: RawTree) { self.tree = tree }

    init(script name: String) throws {
        let script = try JSONDecoder().decode(Script.self, from: try fixture(name))
        (trees, transitions) = (script.trees, script.transitions)
        guard let start = script.trees[script.start] else { throw UITreeError.actionFailed("no tree \(script.start)") }
        tree = start
    }

    func load(_ tree: RawTree) { self.tree = tree }
    func load(named name: String) { if let t = trees[name] { tree = t } }

    func hold() { holding = true }
    func release() {
        holding = false
        held.forEach { $0.resume() }
        held = []
    }

    func walk(root: SourceIdentity?, budget: WalkBudget) async throws -> RawTree {
        walks += 1
        let snapshot = tree
        if holding { await withCheckedContinuation { held.append($0) } }
        return snapshot
    }

    func settle(cap: Duration) async -> SettleReport {
        settles += 1
        return SettleReport()
    }

    func crop(_ id: SourceIdentity, maxEdge: Int) async throws -> Data { Data([0xFF, 0xD8]) }

    func facts(_ id: SourceIdentity) async throws -> TargetFacts {
        if let factsError { throw factsError }
        guard let n = tree.nodes.first(where: { $0.id == id }) else { throw UITreeError.targetGone }
        return TargetFacts(role: n.role, name: n.name, key: n.key, digest: digest(n))
    }

    func perform(_ id: SourceIdentity?, _ action: UIAction) async throws -> ActionReport {
        let name = id.flatMap { id in tree.nodes.first { $0.id == id }?.name } ?? "-"
        performed.append("\(action.name) \(name)")
        if let next = transitions["\(id?.raw ?? "-") \(action.name)"] { load(named: next) }
        if case .set(let v) = action { return ActionReport(readback: v) }
        return ActionReport()
    }
}
