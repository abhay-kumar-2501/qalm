import Foundation
import QalmCore

/// What a reading did to a trigger.
enum TriggerSignal: Equatable {
    case none
    /// The edge: the trigger fires. The text is the trigger's value ("19%", a device name).
    case fire(String)
    /// The predicate went back to false: a pending debounce is cancelled and the edge re-arms.
    case fell
}

/// Edge detection for one rule's trigger (10B.2). It never reads a sensor: the engine feeds it
/// readings from its `passive` subscription and the values it primed from `latest`.
///
/// Priming reads current values and fires nothing, so a condition already true at launch, on
/// enable or on resume does not fire. A leaf with no value yet primes on its first reading,
/// also silently.
@MainActor final class TriggerEvaluator {
    let trigger: Trigger
    let kind: TriggerKind
    private var primed = false
    private var latched = false
    private var known: Set<String> = []
    private var primedEvent: MetricReading?

    init?(trigger: Trigger) {
        guard let kind = TriggerCatalog.kind(trigger.type) else { return nil }
        self.trigger = trigger
        self.kind = kind
    }

    /// Whether the predicate currently holds. Debounce re-checks this; list and event triggers
    /// have nothing to hold.
    var holds: Bool { kind.mode == .predicate ? latched : true }

    /// Reads current values without firing.
    func prime(values: LeafValues, readings: [MetricID: MetricReading]) {
        primed = false
        latched = false
        known = []
        primedEvent = nil
        switch kind.mode {
        case .predicate:
            if let state = kind.predicate?(trigger, values), state != .unknown {
                latched = state == .on
                primed = true
            }
        case .appeared, .disappeared:
            if let leaf = kind.leaves.first, let items = LeafValue.items(values[leaf], leaf: leaf) {
                known = Set(items)
                primed = true
            }
        case .event:
            primedEvent = kind.leaves.first.flatMap { readings[$0] }
            primed = true
        case .clock, .interval, .idle, .calendar:
            break
        }
    }

    /// Feeds one reading. `values` already contains it.
    func process(_ reading: MetricReading, values: LeafValues) -> TriggerSignal {
        guard kind.leaves.contains(reading.id) else { return .none }
        switch kind.mode {
        case .predicate: return processPredicate(values)
        case .appeared, .disappeared: return processList(reading)
        case .event: return processEvent(reading)
        case .clock, .interval, .idle, .calendar: return .none
        }
    }

    private func processPredicate(_ values: LeafValues) -> TriggerSignal {
        guard let state = kind.predicate?(trigger, values) else { return .none }
        if !primed {
            guard state != .unknown else { return .none }
            latched = state == .on
            primed = true
            return .none
        }
        switch state {
        case .unknown, .band:
            return .none
        case .off:
            guard latched else { return .none }
            latched = false
            return .fell
        case .on:
            guard !latched else { return .none }
            latched = true
            return .fire(valueText(values))
        }
    }

    private func processList(_ reading: MetricReading) -> TriggerSignal {
        guard let items = LeafValue.items(reading.value, leaf: reading.id) else { return .none }
        let now = Set(items)
        defer { known = now; primed = true }
        guard primed else { return .none }
        let changed = kind.mode == .appeared ? now.subtracting(known) : known.subtracting(now)
        let matching = changed.sorted().filter { kind.filter?(trigger, $0) ?? true }
        guard let first = matching.first else { return .none }
        return .fire(first)
    }

    private func processEvent(_ reading: MetricReading) -> TriggerSignal {
        if let primedEvent, primedEvent.value == reading.value, primedEvent.date == reading.date { return .none }
        primedEvent = nil
        guard let text = LeafValue.text(reading.value), kind.filter?(trigger, text) ?? true else { return .none }
        return .fire(text)
    }

    /// The value the user sees for a predicate firing: the leaf's reading, with its unit when the
    /// engine can format it (the engine replaces this with the formatted text).
    private func valueText(_ values: LeafValues) -> String {
        guard let leaf = kind.leaves.first else { return "" }
        return LeafValue.text(values[leaf]) ?? ""
    }
}
