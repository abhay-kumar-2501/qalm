import CryptoKit
import Foundation
import QalmCore

/// Loop and stall detection (PRD 6.4): deterministic, cheap, one per step conversation.
///
/// - Repeated call: the same tool with the same input 3 times → an operator note that forces a
///   re-observe; a fourth time → a forced re-plan.
/// - Frozen observation: a read returns exactly what it returned before although 3 or more
///   changing actions ran in between → re-plan.
/// - Ping-pong: two different actions alternating (A, B, A, B) → re-plan.
/// - Step overrun (the action allowance) is counted by the step runner; burn without progress is
///   task-wide and lives in the engine.
struct StallDetector: Sendable {
    enum Stall: String, Sendable, Equatable {
        case repeatedCall, frozenObservation, pingPong, stepOverrun

        var reason: String {
            switch self {
            case .repeatedCall: "it called the same tool with the same input four times"
            case .frozenObservation: "what it observed did not change after three changing actions"
            case .pingPong: "it kept alternating between the same two actions"
            case .stepOverrun: "it used up the step's action allowance"
            }
        }
    }

    enum Signal: Sendable, Equatable {
        case none
        /// Inject an operator note (the third identical call).
        case note(String)
        case stall(Stall)
    }

    private var counts: [String: Int] = [:]
    private var recent: [String] = []
    /// Per read signature: the hash of its last output and the changing actions since.
    private var observations: [String: (hash: String, changingSince: Int)] = [:]

    static func signature(_ tool: String, _ input: JSON) -> String { tool + "|" + hash(input.encodedString) }

    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// Records one acting call and, for a read, what it returned.
    mutating func record(tool: String, input: JSON, changing: Bool, output: String?) -> Signal {
        let sig = Self.signature(tool, input)
        counts[sig, default: 0] += 1
        recent.append(sig)
        if recent.count > 4 { recent.removeFirst(recent.count - 4) }

        var frozen = false
        if changing {
            for key in observations.keys { observations[key]?.changingSince += 1 }
        } else if let output {
            let h = Self.hash(output)
            if let last = observations[sig], last.hash == h, last.changingSince >= 3 { frozen = true }
            observations[sig] = (h, 0)
        }

        let count = counts[sig] ?? 0
        if count >= 4 { return .stall(.repeatedCall) }
        if frozen { return .stall(.frozenObservation) }
        if recent.count == 4, recent[0] == recent[2], recent[1] == recent[3], recent[0] != recent[1] { return .stall(.pingPong) }
        if count == 3 {
            return .note("Operator note: \(tool) was called with the same input three times. Re-observe the current state (take a fresh snapshot or read it again) and change approach before acting again; a fourth identical call ends this step.")
        }
        return .none
    }

    /// After a forced re-observe or a user's "Try again": start counting afresh.
    mutating func reset() {
        counts = [:]
        recent = []
        observations = [:]
    }
}
