import QalmCore
import Testing
@testable import QalmControl

struct ControlPanelKeyMapTests {
    typealias Input = ControlPanelKeyMap.Input

    static func key(_ code: UInt32, _ chars: String = "", shift: Bool = false, other: Bool = false) -> ControlPanelKey? {
        ControlPanelKeyMap.key(for: Input(keyCode: code, characters: chars, shift: shift, otherModifiers: other))
    }

    @Test func arrows() {
        #expect(Self.key(KeyCode.upArrow) == .move(-1))
        #expect(Self.key(KeyCode.downArrow) == .move(1))
        #expect(Self.key(KeyCode.leftArrow) == .adjust(-1))
        #expect(Self.key(KeyCode.rightArrow) == .adjust(1))
        #expect(Self.key(KeyCode.leftArrow, shift: true) == .adjust(-4))
        #expect(Self.key(KeyCode.rightArrow, shift: true) == .adjust(4))
    }

    @Test func activateAndClose() {
        #expect(Self.key(KeyCode.space, " ") == .activate)
        #expect(Self.key(KeyCode.returnKey, "\r") == .activate)
        #expect(Self.key(76, "\u{3}") == .activate)                 // keypad Enter
        #expect(Self.key(KeyCode.escape, "\u{1b}") == .close)
    }

    @Test func digitsSearchAndNeverSwitchAudio() {
        // A digit must not move the call audio: it is typed into the command bar like a letter.
        #expect(Self.key(18, "1") == .handOff("1"))
        #expect(Self.key(25, "9") == .handOff("9"))
    }

    @Test func letters() {
        // Bare letters only ever search: no letter locks, mutes or flips a setting.
        #expect(Self.key(KeyCode.m, "m") == .handOff("m"))
        #expect(Self.key(KeyCode.m, "M", shift: true) == .handOff("M"))
        #expect(Self.key(KeyCode.a, "a") == .handOff("a"))
        #expect(Self.key(KeyCode.d, "d") == .handOff("d"))
        #expect(Self.key(KeyCode.l, "l") == .handOff("l"))
        #expect(Self.key(KeyCode.w, "w") == .handOff("w"))
        #expect(Self.key(KeyCode.a, "A", shift: true) == .handOff("A"))
        #expect(Self.key(KeyCode.v, "v") == .handOff("v"))
    }

    @Test func everyBareLetterIsASearchNeverAnAction() {
        for scalar in "abcdefghijklmnopqrstuvwxyz".unicodeScalars {
            let lower = String(scalar), upper = lower.uppercased()
            #expect(Self.key(0, lower) == .handOff(lower))
            #expect(Self.key(0, upper, shift: true) == .handOff(upper))
        }
    }

    @Test func commandKeysAndOthersPassThrough() {
        #expect(Self.key(KeyCode.m, "m", other: true) == nil)
        #expect(Self.key(KeyCode.upArrow, other: true) == nil)
        #expect(Self.key(KeyCode.tab, "\t") == nil)
        #expect(Self.key(KeyCode.delete, "\u{7f}") == nil)
        #expect(Self.key(27, "-") == nil)
    }
}

struct DeviceSymbolsTests {
    @Test func fromName() {
        #expect(DeviceSymbols.symbol(name: "MacBook Air Speakers") == "laptopcomputer")
        #expect(DeviceSymbols.symbol(name: "AirPods Pro") == "airpodspro")
        #expect(DeviceSymbols.symbol(name: "Sony WH-1000XM5 Headphones") == "headphones")
        #expect(DeviceSymbols.symbol(name: "Living Room HomePod") == "hifispeaker")
        #expect(DeviceSymbols.symbol(name: "LG UltraFine") == "display")
        #expect(DeviceSymbols.symbol(name: "Scarlett 2i2 USB") == "cable.connector")
        #expect(DeviceSymbols.symbol(name: "Mystery") == "speaker.wave.2")
        #expect(DeviceSymbols.symbol(name: "Mystery", scope: .input) == "mic")
    }

    @Test func transportWinsOverTheNameExceptForAirPods() {
        #expect(DeviceSymbols.symbol(name: "Mystery", transport: "Bluetooth") == "headphones")
        #expect(DeviceSymbols.symbol(name: "Mystery", transport: "Built-in") == "laptopcomputer")
        #expect(DeviceSymbols.symbol(name: "Mystery", transport: "HDMI") == "display")
        #expect(DeviceSymbols.symbol(name: "Mystery", transport: "DisplayPort") == "display")
        #expect(DeviceSymbols.symbol(name: "Mystery", transport: "AirPlay") == "hifispeaker")
        #expect(DeviceSymbols.symbol(name: "Mystery", transport: "USB") == "cable.connector")
        #expect(DeviceSymbols.symbol(name: "AirPods Pro", transport: "Bluetooth") == "airpodspro")
        #expect(DeviceSymbols.symbol(name: "Studio", transport: "Virtual") == "speaker.wave.2")
    }
}
