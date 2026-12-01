import Foundation
import QalmCore
import Testing
@testable import QalmIsland

@MainActor @Suite struct ReadoutModelTests {
    private let all: Set<MetricID> = ["power.systemLoad", "battery.power", "battery.isCharging", "thermal.soc.max",
                                      "battery.percent", "cpu.load.total", "memory.pressure"]

    @Test func defaultsUseSystemLoadSocAndBattery() {
        let fields = ReadoutDefaults.fields(available: all)
        #expect(fields.map(\.metric.rawValue) == ["power.systemLoad", "thermal.soc.max", "battery.percent"])
        #expect(fields[0].chargingSubstitute == "battery.power")
        #expect(fields[1].chargingSubstitute == nil)
    }

    @Test func defaultsFallBackWhenAnyDefaultIsMissing() {
        // Undocumented sensors off: no SoC temperature.
        let documented = all.subtracting(["thermal.soc.max", "power.systemLoad"])
        let fields = ReadoutDefaults.fields(available: documented)
        #expect(fields.map(\.metric.rawValue) == ["battery.percent", "cpu.load.total", "memory.pressure"])
        #expect(fields.allSatisfy { $0.chargingSubstitute == nil })
    }

    @Test func emptyCatalogueGivesNoDefaults() {
        #expect(ReadoutDefaults.fields(available: []).isEmpty)
    }

    @Test func storedFieldsWinAndAreCappedAtFour() {
        let stored = (0..<6).map { ReadoutPin(metric: MetricID("m.\($0)")) }
        let effective = ReadoutDefaults.effectiveFields(stored: stored, available: all)
        #expect(effective.count == 4)
        #expect(effective.map(\.metric.rawValue) == ["m.0", "m.1", "m.2", "m.3"])
        #expect(ReadoutDefaults.effectiveFields(stored: [], available: all).count == 3)
    }

    @Test func numericRules() {
        let watts = readoutDescriptor("a.b", unit: .watts)
        let plain = readoutDescriptor("a.c", unit: .none)
        #expect(ReadoutDefaults.isNumeric(watts, latest: .number(3)))
        #expect(ReadoutDefaults.isNumeric(watts, latest: nil))
        #expect(!ReadoutDefaults.isNumeric(plain, latest: nil))
        #expect(!ReadoutDefaults.isNumeric(watts, latest: .text("x")))
        #expect(!ReadoutDefaults.isNumeric(watts, latest: .flag(true)))
        #expect(ReadoutDefaults.isNumeric(watts, latest: .vector([1, 2])))
        let identifying = MetricDescriptor(id: "a.d", category: .system, title: "t", shortLabel: "T", unit: .count,
                                           source: .publicAPI("x"), maxDemand: .slow, isIdentifying: true)
        #expect(!ReadoutDefaults.isNumeric(identifying, latest: .number(1)))
    }

    // MARK: List editing

    @Test func addRemoveMoveAndFormat() {
        var list = [ReadoutPin(metric: "a"), ReadoutPin(metric: "b")]
        list = ReadoutFieldList.adding("c", to: list)
        #expect(list.map(\.metric.rawValue) == ["a", "b", "c"])
        #expect(ReadoutFieldList.adding("c", to: list) == list)              // no duplicates
        list = ReadoutFieldList.adding("d", to: list)
        #expect(ReadoutFieldList.adding("e", to: list) == list)              // max four
        list = ReadoutFieldList.moving(at: 3, by: -2, in: list)
        #expect(list.map(\.metric.rawValue) == ["a", "d", "b", "c"])
        #expect(ReadoutFieldList.moving(at: 0, by: -1, in: list) == list)    // clamped
        #expect(ReadoutFieldList.moving(at: 9, by: 1, in: list) == list)     // bad index
        list = ReadoutFieldList.setting(.shortLabel, at: 1, in: list)
        #expect(list[1].format == .shortLabel)
        list = ReadoutFieldList.removing(at: 0, from: list)
        #expect(list.map(\.metric.rawValue) == ["d", "b", "c"])
        #expect(ReadoutFieldList.removing(at: 7, from: list) == list)
    }

    // MARK: Settings round trip

    @Test func keysHaveTheSpecDefaultsAndNames() {
        let settings = InMemorySettings()
        #expect(settings.get(.islandReadoutEnabled))
        #expect(settings.get(.readoutCompact))
        #expect(settings.get(.readoutColorByState))
        #expect(!settings.get(.readoutFullNoticeShown))
        #expect(settings.get(.readoutPinnedFields).isEmpty)
        #expect(SettingKey<Bool>.islandReadoutEnabled.name == "island.readout.enabled")
        #expect(SettingKey<[ReadoutPin]>.readoutPinnedFields.name == "island.readout.fields")
        #expect(SettingKey<Bool>.readoutCompact.name == "island.readout.compact")
        #expect(SettingKey<Bool>.readoutColorByState.name == "island.readout.colorByState")
        #expect(SettingKey<Bool>.readoutFullNoticeShown.name == "island.readout.fullNoticeShown")
    }

    @Test func settingsRoundTripAndNotifyObservers() {
        let settings = InMemorySettings()
        var seen: [[ReadoutPin]] = []
        let token = settings.observe(.readoutPinnedFields) { seen.append($0) }
        let fields = [ReadoutPin(metric: "cpu.load.total", format: .shortLabel),
                      ReadoutPin(metric: "power.systemLoad", format: .bare, chargingSubstitute: "battery.power")]
        settings.set(.readoutPinnedFields, fields)
        settings.set(.islandReadoutEnabled, false)
        #expect(settings.get(.readoutPinnedFields) == fields)
        #expect(!settings.get(.islandReadoutEnabled))
        #expect(seen == [fields])
        token.cancel()
    }

    @Test func fieldsSurviveJSON() throws {
        let fields = [ReadoutPin(metric: "cpu.load.total", format: .glyph),
                      ReadoutPin(metric: "power.systemLoad", format: .bare, chargingSubstitute: "battery.power")]
        let data = try JSONEncoder().encode(fields)
        #expect(try JSONDecoder().decode([ReadoutPin].self, from: data) == fields)
        // A field written before the substitute existed still decodes.
        let old = Data(#"[{"metric":"cpu.load.total","format":"bare"}]"#.utf8)
        #expect(try JSONDecoder().decode([ReadoutPin].self, from: old) == [ReadoutPin(metric: "cpu.load.total")])
    }

    /// `island.readout.fields` holds Core's `ReadoutPin` (the readout and Telemetry's pin share
    /// the type). Values the readout stored with its former field type decode unchanged, and
    /// every format keeps its stored name.
    @Test func fieldsStoredByTheFormerFieldTypeDecodeAsReadoutPins() throws {
        let stored = Data(#"""
        [{"metric":"power.systemLoad","format":"bare","chargingSubstitute":"battery.power"},
         {"metric":"thermal.soc.max","format":"glyph"},{"metric":"battery.percent","format":"shortLabel"}]
        """#.utf8)
        #expect(try JSONDecoder().decode([ReadoutPin].self, from: stored) == [
            ReadoutPin(metric: "power.systemLoad", format: .bare, chargingSubstitute: "battery.power"),
            ReadoutPin(metric: "thermal.soc.max", format: .glyph),
            ReadoutPin(metric: "battery.percent", format: .shortLabel),
        ])
        #expect(ReadoutPin.Format.allCases.map(\.rawValue) == ["glyph", "shortLabel", "bare"])
        #expect(SettingKey<[ReadoutPin]>.readoutPinnedFields.name == "island.readout.fields")
        // Telemetry's defaults are the readout's own when every default metric exists.
        #expect(ReadoutDefaults.fields(available: Set(ReadoutPin.defaults.map(\.metric))) == ReadoutPin.defaults)
    }
}
