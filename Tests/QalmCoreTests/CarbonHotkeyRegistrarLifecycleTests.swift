import Testing
@testable import QalmCore

/// Regression: the registrar installed a Carbon event handler with an unretained `self` and never
/// removed it, so a release left Carbon holding a dangling pointer.
@MainActor @Suite struct CarbonHotkeyRegistrarLifecycleTests {
    private let combo = KeyCombo.k(KeyCode.space, [.control, .option, .command, .shift])

    @Test func createAndReleaseWithoutRegisteringIsSafe() {
        var registrar: CarbonHotkeyRegistrar? = CarbonHotkeyRegistrar()
        #expect(registrar?.hasHandler == false)
        registrar = nil
    }

    @Test func registerInstallsOneHandlerAndTeardownRemovesIt() {
        let registrar = CarbonHotkeyRegistrar()
        _ = registrar.register(combo, id: 9001)
        #expect(registrar.hasHandler)
        _ = registrar.register(combo, id: 9002)  // still one handler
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
            _ = registrar.register(combo, id: 9003)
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
            _ = registrar.register(combo, id: 9004)
            #expect(registrar.hasHandler)
        }
        #expect(weakRegistrar == nil)
    }
}
