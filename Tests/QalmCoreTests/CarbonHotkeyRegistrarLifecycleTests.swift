import Testing
@testable import QalmCore

/// Regression: the registrar installed a Carbon event handler with an unretained `self` and never
/// removed it, so a release left Carbon holding a dangling pointer.
@MainActor @Suite struct CarbonHotkeyRegistrarLifecycleTests {
    private let combo = KeyCombo.k(KeyCode.space, [.control, .option, .command, .shift])
    private let combo2 = KeyCombo.k(KeyCode.space, [.control, .option, .shift])

    @Test func createAndReleaseWithoutRegisteringIsSafe() {
        var registrar: CarbonHotkeyRegistrar? = CarbonHotkeyRegistrar()
        #expect(registrar?.hasHandler == false)
        registrar = nil
    }

    @Test func registerInstallsOneHandlerAndTeardownRemovesIt() {
        let registrar = CarbonHotkeyRegistrar()
        #expect(registrar.register(combo, id: 9001) == 0)
        #expect(registrar.hasHandler)
        #expect(registrar.register(combo2, id: 9002) == 0)  // still one handler
        #expect(registrar.hasHandler)
        registrar.teardown()
        #expect(!registrar.hasHandler)
        #expect(registrar.registeredCount == 0)
        registrar.teardown()  // idempotent
        #expect(!registrar.hasHandler)
    }

    @Test func repeatedInstallAndTeardownCycles() {
        let registrar = CarbonHotkeyRegistrar()
        for _ in 0..<5 {
            #expect(registrar.register(combo, id: 9003) == 0)
            #expect(registrar.hasHandler)
            registrar.teardown()
            #expect(!registrar.hasHandler)
        }
    }

    @Test func releasingTheRegistrarRemovesItsRegistrations() {
        weak var weakRegistrar: CarbonHotkeyRegistrar?
        do {
            let registrar = CarbonHotkeyRegistrar()
            weakRegistrar = registrar
            #expect(registrar.register(combo, id: 9004) == 0)
            #expect(registrar.hasHandler)
        }
        #expect(weakRegistrar == nil)
    }

    @Test func afterReleaseAFreshRegistrarCanTakeTheSameComboExclusively() {
        do {
            let first = CarbonHotkeyRegistrar()
            #expect(first.register(combo, id: 9005) == 0)
        }
        let second = CarbonHotkeyRegistrar()
        #expect(second.register(combo, id: 9005) == 0)  // would be eventHotKeyExistsErr if leaked
        second.teardown()
    }
}
