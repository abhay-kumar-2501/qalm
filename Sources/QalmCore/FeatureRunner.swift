import Foundation

/// Starts and stops feature modules for the app shell, and tracks which are running.
///
/// Running modules are tracked by object, not `FeatureID`: the three Autopilot targets share one
/// ID. Starting a module calls `start()` and then registers its command providers (several
/// features create their provider in `start()`); stopping it notes the providers, calls `stop()`
/// (which closes every window the feature owns) and unregisters them.
@MainActor public final class FeatureRunner {
    public let modules: [any FeatureModule]
    private let commandBar: any CommandBarHosting
    private var running: Set<ObjectIdentifier> = []

    /// Features whose `start()` captures `context.sensors` or `context.force` (their dashboards,
    /// panels, samplers and rule engines hold on to the hub they were started with). The shell
    /// restarts the running ones when it swaps the hub (`feature.sensors.enabled` changed), so
    /// their windows close and nothing keeps reading a hub that was shut down.
    ///
    /// Control is not one: restarting it would let go of keep-awake, dimming and qalm's mic mute
    /// (the mic would go live mid-call). It follows `feature.sensors.enabled` itself and moves
    /// only its hub subscriptions.
    public static let sensorConsumers: Set<FeatureID> = [.island, .telemetry, .scale, .automations]

    public init(modules: [any FeatureModule], commandBar: any CommandBarHosting) {
        self.modules = modules
        self.commandBar = commandBar
    }

    public func isRunning(_ module: any FeatureModule) -> Bool { running.contains(ObjectIdentifier(module)) }

    /// Running modules, in module order.
    public var runningModules: [any FeatureModule] { modules.filter(isRunning) }

    public var runningIDs: Set<FeatureID> { Set(runningModules.map { type(of: $0).id }) }

    /// Starts or stops one module; does nothing if it is already in that state.
    public func setEnabled(_ module: any FeatureModule, _ enabled: Bool) {
        let key = ObjectIdentifier(module)
        if enabled, !running.contains(key) {
            module.start()
            module.commandProviders.forEach { commandBar.register($0) }
            running.insert(key)
        } else if !enabled, running.contains(key) {
            let providerIDs = module.commandProviders.map(\.id)
            module.stop()
            providerIDs.forEach { commandBar.unregister(providerID: $0) }
            running.remove(key)
        }
    }

    /// Stops every running module (quit).
    public func stopAll() {
        for module in runningModules { setEnabled(module, false) }
    }

    /// Stops every running module whose feature is in `features` (in reverse order), runs
    /// `change`, then starts them again (in module order). Modules that are not running stay
    /// stopped. The shell swaps the sensor hub in `change`, so consumers unsubscribe from the old
    /// hub before it shuts down and pick up the new one when they start. Returns the restarted modules.
    @discardableResult
    public func restart(_ features: Set<FeatureID>, around change: () -> Void = {}) -> [any FeatureModule] {
        let affected = runningModules.filter { features.contains(type(of: $0).id) }
        for module in affected.reversed() { setEnabled(module, false) }
        change()
        for module in affected { setEnabled(module, true) }
        return affected
    }
}
