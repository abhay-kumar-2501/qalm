import Foundation
import QalmCore
import Testing
@testable import QalmSensors

/// Pure logic of the Input group (trackpad, keyboard backlight), with values recorded on the
/// target Mac.
struct InputFormatTests {
    @Test func trackpadInfoText() {
        // MultitouchSupport on this Mac: one built-in device, 12194 × 7408 hundredths of a mm,
        // Force Touch, family 110.
        let builtIn = TrackpadInfoProbe.Device(builtIn: true, widthHundredthsMM: 12194, heightHundredthsMM: 7408,
                                               supportsForce: true, family: 110)
        #expect(TrackpadInfoProbe.infoText([builtIn]) == "Built-in · 121.9 × 74.1 mm · Force Touch · family 110")
        // An external Magic Trackpad listed first is still shown after the built-in one.
        let magic = TrackpadInfoProbe.Device(builtIn: false, widthHundredthsMM: 16000, heightHundredthsMM: 11500,
                                             supportsForce: true, family: 129)
        #expect(TrackpadInfoProbe.infoText([magic, builtIn])
            == "Built-in · 121.9 × 74.1 mm · Force Touch · family 110; External · 160.0 × 115.0 mm · Force Touch · family 129")
        // Missing optional symbols and an unreadable surface drop their parts.
        let bare = TrackpadInfoProbe.Device(builtIn: true, widthHundredthsMM: 0, heightHundredthsMM: 0,
                                            supportsForce: nil, family: nil)
        #expect(TrackpadInfoProbe.infoText([bare]) == "Built-in")
        let noForce = TrackpadInfoProbe.Device(builtIn: true, widthHundredthsMM: 10500, heightHundredthsMM: 7000,
                                               supportsForce: false, family: 98)
        #expect(TrackpadInfoProbe.infoText([noForce]) == "Built-in · 105.0 × 70.0 mm · no Force Touch · family 98")
        #expect(TrackpadInfoProbe.infoText([]) == nil)
    }

    @Test func pressureFlagNeedsTheWholeAPI() {
        #expect(TrackpadPressureProbe.apiAvailable(hasConfigurationClass: true, eventRespondsToPressure: true, eventRespondsToStage: true))
        #expect(!TrackpadPressureProbe.apiAvailable(hasConfigurationClass: false, eventRespondsToPressure: true, eventRespondsToStage: true))
        #expect(!TrackpadPressureProbe.apiAvailable(hasConfigurationClass: true, eventRespondsToPressure: false, eventRespondsToStage: true))
        #expect(!TrackpadPressureProbe.apiAvailable(hasConfigurationClass: true, eventRespondsToPressure: true, eventRespondsToStage: false))
        // On macOS 15+ AppKit has it.
        #expect(TrackpadPressureProbe.liveAvailability())
    }

    @Test func keyboardBacklightPicksTheBuiltInKeyboard() {
        // `copyKeyboardBacklightIDs` returned one ID on this Mac; an external keyboard is skipped.
        #expect(KeyboardBacklightProbe.builtInID([7, 1], isBuiltIn: { $0 == 1 }) == 1)
        #expect(KeyboardBacklightProbe.builtInID([7], isBuiltIn: { _ in false }) == nil)
        #expect(KeyboardBacklightProbe.builtInID([], isBuiltIn: { _ in true }) == nil)
    }
}
