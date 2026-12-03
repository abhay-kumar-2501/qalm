import Carbon

/// The system side of hotkey registration. `HotkeyCenter` talks only to this protocol so the
/// clash logic can be tested with a fake.
@MainActor public protocol HotkeyRegistrar: AnyObject {
    /// Called on the main thread with the id passed to `register` when a hotkey fires.
    var onPressed: (@MainActor (UInt32) -> Void)? { get set }
    /// Returns an OSStatus; `0` (noErr) means registered.
    func register(_ combo: KeyCombo, id: UInt32) -> Int32
    func unregister(id: UInt32)
}

/// Carbon `RegisterEventHotKey` on the application event target with `kEventHotKeyExclusive`,
/// and one `InstallEventHandler` for `kEventClassKeyboard / kEventHotKeyPressed`.
/// No event taps, no global monitors.
///
/// The handler's userData is a retained box (holding only a weak reference back to the registrar),
/// kept alive for exactly as long as the handler is installed. `teardown()` and `deinit` remove the
/// handler and every hotkey, then release the box, so Carbon can never call into a freed registrar.
@MainActor public final class CarbonHotkeyRegistrar: HotkeyRegistrar {
    private final class Box: @unchecked Sendable {
        weak var registrar: CarbonHotkeyRegistrar?
        init(_ registrar: CarbonHotkeyRegistrar) { self.registrar = registrar }
    }

    public var onPressed: (@MainActor (UInt32) -> Void)?
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handlerRef: EventHandlerRef?
    private var box: Unmanaged<Box>?
    /// 'QALM'
    private nonisolated static let signature: OSType = 0x5141_4C4D

    /// Internal for tests: whether the Carbon event handler is currently installed.
    var hasHandler: Bool { handlerRef != nil }
    /// Internal for tests: how many hotkeys are registered.
    var registeredCount: Int { refs.count }

    public init() {}

    isolated deinit { teardown() }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let box = Unmanaged.passRetained(Box(self))
        var ref: EventHandlerRef?
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr, hotKeyID.signature == CarbonHotkeyRegistrar.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let id = hotKeyID.id
            // Carbon delivers application-target events on the main thread.
            MainActor.assumeIsolated {
                Unmanaged<Box>.fromOpaque(userData).takeUnretainedValue().registrar?.onPressed?(id)
            }
            return noErr
        }, 1, &spec, box.toOpaque(), &ref)
        if status == noErr, let ref {
            handlerRef = ref
            self.box = box
        } else {
            box.release()
        }
    }

    /// Removes every hotkey and the event handler, then releases the handler's context.
    /// Safe to call repeatedly; the next `register` installs a fresh handler.
    public func teardown() {
        for ref in refs.values { UnregisterEventHotKey(ref) }
        refs.removeAll()
        if let handlerRef { RemoveEventHandler(handlerRef) }
        handlerRef = nil
        box?.release()
        box = nil
    }

    public func register(_ combo: KeyCombo, id: UInt32) -> Int32 {
        installHandlerIfNeeded()
        unregister(id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers.carbonFlags,
                                         EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(),
                                         OptionBits(kEventHotKeyExclusive), &ref)
        if status == noErr, let ref { refs[id] = ref }
        return status
    }

    public func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
    }
}
