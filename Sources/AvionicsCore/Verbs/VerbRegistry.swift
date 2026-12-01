import Foundation

/// Core's verb registry (`AppContext.verbs`).
///
/// - Verb IDs are global. A second feature registering an ID another feature owns is refused
///   and logged (the first owner wins); the same feature registering again replaces its verb
///   in place, so `start()` may run more than once.
/// - A verb whose feature is switched off (`feature.<id>.enabled` false) is hidden from `verb(_:)`
///   and `all` at once, whether or not the feature has unregistered it yet; callers then get
///   `failed("feature is off")` from `run`.
@MainActor public final class VerbRegistry: VerbRegistering {
    private var verbs: [String: Verb] = [:]
    private var order: [String] = []
    private let settings: (any SettingsStoring)?
    private let log: Log
    private let observers = ObserverList<() -> Void>()
    private var settingTokens: [ObservationToken] = []

    /// - Parameter settings: the feature switches; nil treats every feature as on (tests).
    public init(settings: (any SettingsStoring)? = nil, log: Log = Log()) {
        self.settings = settings
        self.log = log
        if let settings {
            for feature in FeatureID.allCases {
                settingTokens.append(settings.observe(.featureEnabled(feature)) { [weak self] _ in
                    self?.notify()
                })
            }
        }
    }

    // MARK: VerbRegistering

    public func register(_ verb: Verb) {
        if let existing = verbs[verb.id] {
            guard existing.feature == verb.feature else {
                log.error("Verb \(verb.id) is already registered by \(existing.feature.rawValue); "
                          + "ignoring the registration from \(verb.feature.rawValue)", category: "verbs")
                return
            }
        } else {
            order.append(verb.id)
        }
        verbs[verb.id] = verb
        notify()
    }

    public func verb(_ id: String) -> Verb? {
        guard let verb = verbs[id], isEnabled(verb.feature) else { return nil }
        return verb
    }

    public var all: [Verb] {
        order.compactMap { verbs[$0] }.filter { isEnabled($0.feature) }
    }

    // MARK: Extras

    /// Removes one verb. Features normally call `unregisterAll(for:)` from `stop()`.
    public func unregister(_ id: String) {
        guard verbs.removeValue(forKey: id) != nil else { return }
        order.removeAll { $0 == id }
        notify()
    }

    /// Removes every verb the feature registered (from the feature's `stop()`).
    public func unregisterAll(for feature: FeatureID) {
        let ids = order.filter { verbs[$0]?.feature == feature }
        guard !ids.isEmpty else { return }
        ids.forEach { verbs.removeValue(forKey: $0) }
        order.removeAll { ids.contains($0) }
        notify()
    }

    /// Called whenever the visible set may have changed (registration, removal, a feature switch).
    /// The Automations editor and the Autopilot tool list use it.
    public func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken {
        observers.add(onChange)
    }

    private func isEnabled(_ feature: FeatureID) -> Bool {
        settings?.get(.featureEnabled(feature)) ?? true
    }

    private func notify() {
        observers.all.forEach { $0() }
    }
}

public extension VerbRegistering {
    /// Looks the verb up, checks the parameters and runs it. A missing verb (unknown, or its
    /// feature is off) gives `failed("feature is off")`; invalid parameters give `failed` with
    /// the problems, without running anything. The caller decides on confirmation from `effect`
    /// before calling this: a verb never asks for confirmation itself.
    func run(_ id: String, _ params: [String: VerbValue], context: VerbContext) async -> VerbOutcome {
        guard let verb = verb(id) else { return .failed("feature is off") }
        let problems = verb.validate(params)
        guard problems.isEmpty else { return .failed(problems.joined(separator: "; ")) }
        return await verb.run(params, context)
    }

    /// The effect class of a call, or nil when the verb is not available.
    func effect(of id: String, _ params: [String: VerbValue]) -> VerbEffect? {
        verb(id)?.effect(params)
    }

    /// The verbs one feature owns, in registration order.
    func verbs(of feature: FeatureID) -> [Verb] { all.filter { $0.feature == feature } }
}
