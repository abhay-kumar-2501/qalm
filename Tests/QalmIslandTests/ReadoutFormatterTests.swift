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

    /// E#13: the descriptor's width never adds more than one figure space, so the gaps between
    /// fields stay even whatever the digits are.
    @Test func paddingIsCappedAtOneFigureSpace() {
        let samples: [[String: Double]] = [
            ["power.systemLoad": 7.5, "thermal.soc.max": 41, "battery.percent": 82],
            ["power.systemLoad": 21.6, "thermal.soc.max": 103, "battery.percent": 100],
            ["power.systemLoad": 0, "thermal.soc.max": 5, "battery.percent": 3],
        ]
        for values in samples {
            for run in output(values).runs {
                #expect(run.text.filter { String($0) == HUDFormat.figureSpace }.count <= 1)
            }
        }
        // A one-digit percent used to get two figure spaces.
        let single = output(["battery.percent": 7], fields: [ReadoutPin(metric: "battery.percent", format: .bare)])
        #expect(single.text == HUDFormat.figureSpace + "7%")
    }

    @Test func missingValuesStayPlainAndCapPadding() {
        let missing = output([:])
        #expect(missing.text.contains("--"))
        #expect(missing.runs.allSatisfy { $0.state == .normal })
        #expect(missing.runs.allSatisfy { $0.text.filter { String($0) == HUDFormat.figureSpace }.count <= 1 })
    }

    @Test func nonNumericAndNonFiniteReadingsCountAsMissing() {
        let text = ReadoutFormatter.output(
            fields: defaults, descriptors: descriptors,
            values: ["power.systemLoad": .text("x"), "thermal.soc.max": .number(.nan), "battery.percent": .flag(true)],
            isCharging: false, compact: true, colorByState: true, level: .full).text
        #expect(text.components(separatedBy: "--").count == 4)
    }

    /// E#2: a bare U+26A1 draws as a color emoji in the menu bar; U+FE0E selects the text form.
    @Test func theBoltAsksForTextPresentation() {
        #expect(ReadoutFormatter.bolt.unicodeScalars.map(\.value) == [0x26A1, 0xFE0E])
        let on = output(sample, charging: true)
        #expect(on.runs[0].text.hasPrefix(ReadoutFormatter.bolt))
        #expect(on.runs[0].text.unicodeScalars.contains { $0.value == 0xFE0E })
        #expect(ReadoutFormatter.glyph(for: readoutDescriptor("a.b", unit: .watts)).unicodeScalars.last?.value == 0xFE0E)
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
        #expect(charging.runs[0].text == ReadoutFormatter.bolt + pad + "21.6W")
        let unplugged = output(sample, charging: false)
        #expect(unplugged.runs[0].text == pad + "7.5W")
    }

    @Test func substituteMissingFromTheCatalogueKeepsTheOriginalMetric() {
        var reduced = descriptors
        reduced.removeValue(forKey: "battery.power")
        let text = ReadoutFormatter.output(fields: defaults, descriptors: reduced,
                                           values: [MetricID("power.systemLoad"): .number(7)],
                                           isCharging: true, compact: true, colorByState: true, level: .full).text
        #expect(!text.contains(ReadoutFormatter.bolt))
        #expect(text.contains("7.0W"))
    }

    @Test func formatsGlyphShortLabelAndBare() {
        let fields = [ReadoutPin(metric: "thermal.soc.max", format: .glyph),
                      ReadoutPin(metric: "battery.percent", format: .shortLabel),
                      ReadoutPin(metric: "cpu.load.total", format: .bare)]
        let runs = output(["thermal.soc.max": 41, "battery.percent": 82, "cpu.load.total": 7], fields: fields).runs
        #expect(runs[0].text == "T\(HUDFormat.figureSpace)41°C")
        #expect(runs[2].text == "BAT \(HUDFormat.figureSpace)82%")
        #expect(runs[4].text == "\(HUDFormat.figureSpace)7%")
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
        #expect(ReadoutFormatter.glyph(for: readoutDescriptor("a.b", unit: .watts)) == ReadoutFormatter.bolt)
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

    @Test func onlyCautionAndWarningGetAColour() {
        #expect(ReadoutStyle.color(for: .normal) == nil)
        // E#3: the system colors, which adapt to a dark menu bar, not light-palette hex values.
        #expect(ReadoutStyle.color(for: .caution) == NSColor.systemOrange)
        #expect(ReadoutStyle.color(for: .warning) == NSColor.systemRed)
        let runs = [ReadoutRun(text: "a", state: .normal), ReadoutRun(text: "b", state: .caution)]
        let attributed = ReadoutStyle.attributedTitle(runs, colorByState: true)
        #expect(attributed.string == "ab")
        #expect(attributed.attribute(.foregroundColor, at: 0, effectiveRange: nil) == nil)
        #expect(attributed.attribute(.foregroundColor, at: 1, effectiveRange: nil) != nil)
        let plain = ReadoutStyle.attributedTitle(runs, colorByState: false)
        #expect(plain.attribute(.foregroundColor, at: 1, effectiveRange: nil) == nil)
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
