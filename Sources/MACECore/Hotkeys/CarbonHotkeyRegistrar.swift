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
@MainActor public final class CarbonHotkeyRegistrar: HotkeyRegistrar {
    public var onPressed: (@MainActor (UInt32) -> Void)?
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handlerRef: EventHandlerRef?
    /// 'MACE'
    private nonisolated static let signature: OSType = 0x4D41_4345

    public init() {}

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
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
                let registrar = Unmanaged<CarbonHotkeyRegistrar>.fromOpaque(userData).takeUnretainedValue()
                registrar.onPressed?(id)
            }
            return noErr
        }, 1, &spec, context, &handlerRef)
        if status != noErr { handlerRef = nil }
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
