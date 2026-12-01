import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

@MainActor @Suite struct ReadoutFormatterTests {
    private let descriptors = defaultDescriptors()
    private var defaults: [ReadoutPin] {
        ReadoutDefaults.fields(available: Set(descriptors.keys))
    }

    private func output(_ values: [String: Double], fields: [ReadoutPin]? = nil, charging: Bool = false,
                        compact: Bool = true, colour: Bool = true,
                        level: ReadoutLadder.Level = .full) -> ReadoutOutput {
        ReadoutFormatter.output(fields: fields ?? defaults, descriptors: descriptors,
                                values: Dictionary(uniqueKeysWithValues: values.map { (MetricID($0.key), MetricValue.number($0.value)) }),
                                isCharging: charging, compact: compact, colorByState: colour, level: level)
    }

    private let sample: [String: Double] = ["power.systemLoad": 7.5, "battery.power": 21.6,
                                            "thermal.soc.max": 41, "battery.percent": 82]

    // MARK: Widths

    @Test func widthComesFromRangeAndFractionDigits() {
        #expect(ReadoutFormatter.width(for: descriptors["power.systemLoad"]!) == 5)   // 100 -> 3 digits + ".0"
        #expect(ReadoutFormatter.width(for: descriptors["battery.power"]!) == 6)      // sign + 3 + ".0"
        #expect(ReadoutFormatter.width(for: descriptors["thermal.soc.max"]!) == 3)
        #expect(ReadoutFormatter.width(for: descriptors["battery.percent"]!) == 3)
        #expect(ReadoutFormatter.width(for: readoutDescriptor("a.b", unit: .watts, fraction: 2)) == 6)   // no range: 3 digits
        #expect(ReadoutFormatter.width(for: readoutDescriptor("a.c", unit: .bytesPerSecond)) == 4)
        #expect(ReadoutFormatter.width(for: readoutDescriptor("a.d", unit: .none, range: 0...9)) == 1)
    }

    @Test func textWidthIsIdenticalForDifferentValues() {
        let a = output(["power.systemLoad": 7.5, "thermal.soc.max": 41, "battery.percent": 82])
        let b = output(["power.systemLoad": 21.6, "thermal.soc.max": 103, "battery.percent": 100])
        let c = output(["power.systemLoad": 0, "thermal.soc.max": 5, "battery.percent": 3])
        #expect(a.text != b.text)
        #expect(a.text.count == b.text.count)
        #expect(a.text.count == c.text.count)
        for (x, y) in zip(a.runs, b.runs) { #expect(x.text.count == y.text.count) }
    }

    @Test func missingValuesKeepTheSameWidth() {
        let present = output(sample)
        let missing = output([:])
        #expect(missing.text.count == present.text.count)
        #expect(missing.text.contains("--"))
        #expect(missing.runs.allSatisfy { $0.state == .normal })
        let oneMissing = output(["thermal.soc.max": 41, "battery.percent": 82])
        #expect(oneMissing.text.count == present.text.count)
    }

    @Test func nonNumericAndNonFiniteReadingsCountAsMissing() {
        let text = ReadoutFormatter.output(
            fields: defaults, descriptors: descriptors,
            values: ["power.systemLoad": .text("x"), "thermal.soc.max": .number(.nan), "battery.percent": .flag(true)],
            isCharging: false, compact: true, colorByState: true, level: .full).text
        #expect(text.components(separatedBy: "--").count == 4)
    }

    @Test func widthIsStableAcrossChargingChanges() {
        let on = output(sample, charging: true)
        let off = output(sample, charging: false)
        // The bolt adds one character; the number part is padded to the wider descriptor either way.
        #expect(on.text.count == off.text.count + 1)
        #expect(on.runs[0].text.filter { $0 != "⚡" }.count == off.runs[0].text.count)
    }

    // MARK: Content

    @Test func compactRemovesTheSpaceBeforeTheUnit() {
        let compact = output(sample, compact: true).text
        let spaced = output(sample, compact: false).text
        #expect(!compact.contains(HUDFormat.thinSpace))
        #expect(spaced.contains(HUDFormat.thinSpace))
        #expect(compact.contains("41°C"))
        #expect(compact.hasSuffix("82%"))
        #expect(spaced.contains("41\(HUDFormat.thinSpace)°C"))
    }

    @Test func defaultsShowTheBoltWhileChargingAndBatteryPower() {
        let charging = output(sample, charging: true)
        let pad = HUDFormat.figureSpace
        #expect(charging.runs[0].text == "⚡" + pad + pad + "21.6W")
        let unplugged = output(sample, charging: false)
        #expect(unplugged.runs[0].text == pad + pad + pad + "7.5W")
    }

    @Test func substituteMissingFromTheCatalogueKeepsTheOriginalMetric() {
        var reduced = descriptors
        reduced.removeValue(forKey: "battery.power")
        let text = ReadoutFormatter.output(fields: defaults, descriptors: reduced,
                                           values: [MetricID("power.systemLoad"): .number(7)],
                                           isCharging: true, compact: true, colorByState: true, level: .full).text
        #expect(!text.contains("⚡"))
        #expect(text.contains("7.0W"))
    }

    @Test func formatsGlyphShortLabelAndBare() {
        let fields = [ReadoutPin(metric: "thermal.soc.max", format: .glyph),
                      ReadoutPin(metric: "battery.percent", format: .shortLabel),
                      ReadoutPin(metric: "cpu.load.total", format: .bare)]
        let runs = output(["thermal.soc.max": 41, "battery.percent": 82, "cpu.load.total": 7], fields: fields).runs
        #expect(runs[0].text == "T\(HUDFormat.figureSpace)41°C")
        #expect(runs[2].text == "BAT \(HUDFormat.figureSpace)82%")
        #expect(runs[4].text == "\(HUDFormat.figureSpace)\(HUDFormat.figureSpace)7%")
    }

    @Test func fieldsAreSeparatedByTwoSpaces() {
        #expect(output(sample).runs.map(\.text).filter { $0 == ReadoutFormatter.separator }.count == 2)
    }

    @Test func fieldsWithoutADescriptorAreSkipped() {
        let fields = [ReadoutPin(metric: "no.such"), ReadoutPin(metric: "battery.percent")]
        let result = output(sample, fields: fields)
        #expect(result.runs.count == 1)
        #expect(result.text.hasSuffix("82%"))
    }

    @Test func glyphTableFallsBackToTheShortLabel() {
        #expect(ReadoutFormatter.glyph(for: readoutDescriptor("a.b", unit: .watts)) == "⚡")
        #expect(ReadoutFormatter.glyph(for: readoutDescriptor("a.c", unit: .lux, short: "LUX")) == "LUX")
    }

    // MARK: State colour

    @Test func stateFollowsTheDescriptorThresholds() {
        let hot = output(["power.systemLoad": 7, "thermal.soc.max": 90, "battery.percent": 82])
        #expect(hot.runs.filter { $0.text != ReadoutFormatter.separator }.map(\.state) == [.normal, .caution, .normal])
        let critical = output(["power.systemLoad": 7, "thermal.soc.max": 101, "battery.percent": 5])
        #expect(critical.runs.filter { $0.text != ReadoutFormatter.separator }.map(\.state) == [.normal, .warning, .warning])
        let off = output(["power.systemLoad": 7, "thermal.soc.max": 101, "battery.percent": 5], colour: false)
        #expect(off.runs.allSatisfy { $0.state == .normal })
    }

    @Test func onlyCautionAndWarningGetASystemColour() {
        #expect(ReadoutStyle.color(for: .normal) == nil)
        #expect(ReadoutStyle.color(for: .caution) == .systemOrange)
        #expect(ReadoutStyle.color(for: .warning) == .systemRed)
        #expect(ReadoutStyle.font == NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium))
    }

    // MARK: Marks split from text

    private func pieces(_ values: [String: Double], fields: [ReadoutPin], charging: Bool = false,
                        level: ReadoutLadder.Level = .full) -> [ReadoutPiece] {
        ReadoutFormatter.pieces(fields: fields, descriptors: descriptors,
                                values: Dictionary(uniqueKeysWithValues: values.map { (MetricID($0.key), MetricValue.number($0.value)) }),
                                isCharging: charging, compact: true, colorByState: true, level: level)
    }

    @Test func piecesSplitTheMarkFromTheText() {
        let fields = [ReadoutPin(metric: "thermal.soc.max", format: .glyph),
                      ReadoutPin(metric: "battery.percent", format: .shortLabel),
                      ReadoutPin(metric: "cpu.load.total", format: .bare)]
        let values: [String: Double] = ["thermal.soc.max": 41, "battery.percent": 82, "cpu.load.total": 7]
        let split = pieces(values, fields: fields)
        #expect(split.map(\.mark) == [.symbol("thermometer.medium"), .label("BAT"), .none])
        let pad = HUDFormat.figureSpace
        #expect(split.map(\.body) == ["\(pad)41°C", "\(pad)82%", "\(pad)\(pad)7%"])
        // The plain text (tooltip, Island fallback) is unchanged: character mark + body.
        #expect(output(values, fields: fields).text == split.map(\.text).joined(separator: ReadoutFormatter.separator))
    }

    @Test func theChargingSubstituteShowsTheBoltSymbol() {
        let charging = pieces(sample, fields: defaults, charging: true)
        #expect(charging[0].mark == .symbol("bolt.fill"))
        #expect(charging[0].textMark == "⚡")
        #expect(pieces(sample, fields: defaults)[0].mark == .none)
        // Below full there are no marks.
        let glyphs = [ReadoutPin(metric: "thermal.soc.max", format: .glyph)]
        #expect(pieces(sample, fields: glyphs, level: .compact)[0].mark == .none)
    }

    @Test func symbolTableFollowsTheSpec() {
        func symbol(_ id: String, _ unit: MetricUnit, _ value: Double? = nil) -> String? {
            ReadoutSymbols.symbol(for: readoutDescriptor(id, unit: unit), value: value)
        }
        #expect(symbol("power.systemLoad", .watts) == "bolt.fill")
        #expect(symbol("thermal.soc.max", .celsius) == "thermometer.medium")
        #expect(symbol("cpu.load.total", .percent) == "cpu")
        #expect(symbol("memory.pressure", .percent) == "memorychip")
        #expect(symbol("battery.percent", .percent, 82) == "battery.75percent")
        #expect(symbol("battery.percent", .percent, 9) == "battery.0percent")
        #expect(symbol("battery.percent", .percent, 96) == "battery.100percent")
        #expect(symbol("display.brightness", .percent) == "sun.max")
        #expect(symbol("display.nits", .nits) == "sun.max")
        #expect(symbol("network.down", .bytesPerSecond) == "arrow.down")
        #expect(symbol("network.up", .bytesPerSecond) == "arrow.up")
        #expect(symbol("storage.write", .bytesPerSecond) == "arrow.up")
        #expect(symbol("wifi.rssi", .dBm) == "wifi")
        #expect(symbol("storage.available", .bytes) == "internaldrive")
        #expect(symbol("a.lux", .lux) == nil)
        // Without a symbol the glyph format falls back to the short label.
        #expect(ReadoutSymbols.mark(for: readoutDescriptor("a.lux", unit: .lux, short: "LUX"), format: .glyph, value: nil,
                                    chargingBolt: false) == .label("LUX"))
        for name in ["bolt.fill", "thermometer.medium", "cpu", "memorychip", "battery.75percent", "sun.max", "arrow.down",
                     "arrow.up", "wifi", "internaldrive", ReadoutSymbols.alert] {
            #expect(ReadoutSymbols.image(name) != nil, "\(name) is not an SF Symbol")
        }
    }

    @Test func spokenReadoutUsesWordsForUnits() {
        let fields = [ReadoutPin(metric: "power.systemLoad"), ReadoutPin(metric: "thermal.soc.max"),
                      ReadoutPin(metric: "battery.percent")]
        let values: [String: Double] = ["power.systemLoad": 7.1, "thermal.soc.max": 41, "battery.percent": 5]
        #expect(ReadoutFormatter.spoken(pieces(values, fields: fields))
                == "System load 7.1 watts, SoC temperature 41 degrees Celsius, Battery 5 percent, warning")
    }

    // MARK: Ladder levels

    @Test func compactLevelDropsGlyphsAndSpaces() {
        let fields = [ReadoutPin(metric: "thermal.soc.max", format: .glyph),
                      ReadoutPin(metric: "battery.percent", format: .shortLabel)]
        let values: [String: Double] = ["thermal.soc.max": 41, "battery.percent": 82]
        let full = output(values, fields: fields, compact: false)
        let compact = output(values, fields: fields, compact: false, level: .compact)
        #expect(full.text.contains("T"))
        #expect(!compact.text.contains("T"))
        #expect(!compact.text.contains("BAT"))
        #expect(!compact.text.contains(HUDFormat.thinSpace))
        #expect(compact.text.count < full.text.count)
    }

    @Test func droppedLevelsRemoveFieldsFromTheEnd() {
        let three = defaults
        let one = output(sample, fields: three, level: .dropped(1))
        #expect(one.runs.filter { $0.text != ReadoutFormatter.separator }.count == 2)
        let two = output(sample, fields: three, level: .dropped(2))
        #expect(two.runs.count == 1)
        let beyond = output(sample, fields: three, level: .dropped(9))
        #expect(beyond.runs.count == 1, "never fewer than one field")
    }

    @Test func glyphAndIslandLevelsKeepTheFullReadout() {
        let full = output(sample).text
        #expect(output(sample, level: .glyph).text == full)
        #expect(output(sample, level: .island).text == full)
    }

    @Test func ringFractionUsesTheRange() {
        #expect(ReadoutRing.fraction(value: 50, range: 0...100) == 0.5)
        #expect(ReadoutRing.fraction(value: 150, range: 0...100) == 1)
        #expect(ReadoutRing.fraction(value: -5, range: 0...100) == 0)
        #expect(ReadoutRing.fraction(value: nil, range: 0...100) == nil)
        #expect(ReadoutRing.fraction(value: 5, range: nil) == nil)
    }
}
