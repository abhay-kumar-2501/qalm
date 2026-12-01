import Foundation
import QalmCore

/// The per-task blackboard (PRD 4.4): steps pass data through typed values, never through a
/// shared conversation or the pasteboard. A later step's brief carries only the keys produced by
/// the steps it declared in `dependsOn`. Every value carries taint labels (PRD 8.5).
///
/// Persisted as `blackboard.json` after every step (PRD 4.9), so a resumed task reuses it.
struct Blackboard: Sendable, Equatable {
    struct Value: Sendable, Equatable {
        var value: JSON
        /// The step that wrote it.
        var step: Int
        var taint: Set<TaintLabel>

        var isUntrusted: Bool { taint.contains { $0.kind == .untrusted } }
    }

    private(set) var values: [String: Value] = [:]
    /// Keys in the order they were first written.
    private(set) var order: [String] = []

    /// A string that is a JSON object or array is stored parsed, so `$key.field` resolves.
    mutating func write(_ key: String, _ raw: JSON, step: Int, taint: Set<TaintLabel>) {
        var value = raw
        if let text = raw.stringValue, let parsed = try? JSON.parse(text), parsed.objectValue != nil || parsed.arrayValue != nil {
            value = parsed
        }
        if values[key] == nil { order.append(key) }
        values[key] = Value(value: value, step: step, taint: taint)
    }

    subscript(key: String) -> Value? { values[key] }

    /// Plain values, for post-condition references.
    var plain: [String: JSON] { values.mapValues(\.value) }

    /// The values the given steps produced, in write order.
    func values(producedBy steps: Set<Int>) -> [(key: String, value: Value)] {
        order.compactMap { key in values[key].flatMap { steps.contains($0.step) ? (key, $0) : nil } }
    }

    /// Values a re-plan no longer needs (those of steps that were replaced).
    mutating func remove(producedBy steps: Set<Int>) {
        let drop = Set(values.filter { steps.contains($0.value.step) }.keys)
        values = values.filter { !drop.contains($0.key) }
        order.removeAll { drop.contains($0) }
    }
}
