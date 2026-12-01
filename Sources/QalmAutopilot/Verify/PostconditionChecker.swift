import CryptoKit
import Foundation
import QalmCore

/// Evaluates post-conditions without a model (PRD 4.3 "Verify" layer 1, 6.1).
///
/// The engine reads files and the AX tree itself; kinds only a tools target can read (EventKit,
/// Mail) go to the evaluators it registered, looked up by kind. A kind nobody can evaluate, and
/// `judged`, are `.unknown`: the independent verifier decides those. Nothing here ever turns an
/// unreadable state into "holds".
struct PostconditionChecker: Sendable {
    let evaluators: [any PostconditionEvaluating]
    let ax: (any AXDriving)?
    let blackboard: [String: JSON]

    init(evaluators: [any PostconditionEvaluating] = [], ax: (any AXDriving)? = nil, blackboard: [String: JSON] = [:]) {
        self.evaluators = evaluators
        self.ax = ax
        self.blackboard = blackboard
    }

    /// The v2 deterministic check as a post-condition: every result path exists.
    static func resultPaths(_ links: [String]) -> Postcondition? {
        let paths = links.filter { $0.hasPrefix("/") || $0.hasPrefix("~/") || $0.hasPrefix("file://") }
        guard !paths.isEmpty else { return nil }
        let conditions = paths.map { Postcondition.fileExists(path: $0, minSize: nil, sha256: nil) }
        return conditions.count == 1 ? conditions[0] : .all(conditions)
    }

    static func path(_ raw: String) -> String {
        raw.hasPrefix("file://") ? (URL(string: raw)?.path ?? raw) : (raw as NSString).expandingTildeInPath
    }

    func evaluate(_ condition: Postcondition) async -> PostconditionResult {
        switch condition {
        case .fileExists(let raw, let minSize, let sha256):
            let path = Self.path(raw)
            let name = (path as NSString).abbreviatingWithTildeInPath
            guard FileManager.default.fileExists(atPath: path) else { return .fails("missing: \(name)") }
            if let minSize {
                let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
                guard size >= minSize else { return .fails("\(name) is \(size) bytes, expected at least \(minSize)") }
            }
            if let sha256 {
                guard let data = FileManager.default.contents(atPath: path) else { return .unknown("\(name) could not be read") }
                let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard digest == sha256.lowercased() else { return .fails("\(name) has different content than expected") }
            }
            return .holds("\(name) exists")
        case .fileAbsent(let raw):
            let path = Self.path(raw)
            let name = (path as NSString).abbreviatingWithTildeInPath
            return FileManager.default.fileExists(atPath: path) ? .fails("\(name) is still there") : .holds("\(name) is gone")
        case .folderContains(let raw, let count):
            let path = Self.path(raw)
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: path) else {
                return .fails("\((path as NSString).abbreviatingWithTildeInPath) is not a readable folder")
            }
            let visible = items.filter { !$0.hasPrefix(".") }.count
            return visible >= count ? .holds("the folder holds \(visible) items") : .fails("the folder holds \(visible) items, expected \(count)")
        case .axValue(let app, let selector, let expected):
            guard let ax, let node = Self.node(selector) else { return .unknown("the element cannot be read") }
            do {
                let details = try await ax.details(app: app, node: node)
                if details.node.isSecure { return .unknown("a secure field is never read") }
                let value = details.node.value ?? ""
                // Snapshots cap values at 200 characters; compare what can be read.
                let comparable = String(expected.prefix(AXSnapshot.maxValueCharacters))
                return value == expected || (expected.count > AXSnapshot.maxValueCharacters && value == comparable)
                    ? .holds("node \(node) now holds the text") : .fails("node \(node) holds different text")
            } catch {
                return .unknown("the element could not be read: \((error as? AXDriverError)?.message ?? "\(error)")")
            }
        case .axExists(let app, let selector):
            guard let ax, let node = Self.node(selector) else { return .unknown("the element cannot be read") }
            do {
                _ = try await ax.details(app: app, node: node)
                return .holds("node \(node) exists")
            } catch AXDriverError.staleNode {
                return .fails("node \(node) is gone")
            } catch {
                return .unknown("the element could not be read")
            }
        case .blackboardHas(let key):
            return blackboard[key] != nil ? .holds("\(key) is on the blackboard") : .unknown("no blackboard value \(key)")
        case .all(let parts):
            var evidence: [String] = []
            var unknown: String?
            for part in parts {
                switch await evaluate(part) {
                case .fails(let why): return .fails(why)
                case .unknown(let why): unknown = unknown ?? why
                case .holds(let why): evidence.append(why)
                }
            }
            if let unknown { return .unknown(unknown) }
            return .holds(evidence.count <= 3 ? evidence.joined(separator: "; ") : "all \(evidence.count) checks hold")
        case .any(let parts):
            var failures: [String] = []
            var unknown: String?
            for part in parts {
                switch await evaluate(part) {
                case .holds(let why): return .holds(why)
                case .unknown(let why): unknown = unknown ?? why
                case .fails(let why): failures.append(why)
                }
            }
            if let unknown { return .unknown(unknown) }
            return .fails(failures.first ?? "no alternative holds")
        case .judged:
            return .unknown("judged by the verifier")
        default:
            guard let evaluator = evaluators.first(where: { $0.kinds.contains(condition.kind) }) else {
                return .unknown("no evaluator for \(condition.kind)")
            }
            return await evaluator.evaluate(condition)
        }
    }

    /// `node:<id>` (or a bare id) → the snapshot node id.
    static func node(_ selector: String) -> Int? {
        Int(selector.hasPrefix("node:") ? String(selector.dropFirst(5)) : selector)
    }
}
