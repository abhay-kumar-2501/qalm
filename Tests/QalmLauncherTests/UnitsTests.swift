import Foundation
import Testing
@testable import QalmLauncher

struct UnitsTests {
    @Test func specExamples() {
        #expect(UnitConverter.convert("12 km in mi")?.resultText == "7.456 mi")
        #expect(UnitConverter.convert("70 F to C")?.resultText == "21.11 °C")
    }

    @Test(arguments: [
        ("1 mi to km", "1.609 km"), ("100 cm to m", "1 m"), ("5 ft in cm", "152.4 cm"),
        ("1 kg to lb", "2.205 lb"), ("16 oz to g", "453.6 g"), ("0 C to F", "32 °F"),
        ("300 K to C", "26.85 °C"), ("100 °C to °F", "212 °F"), ("1 gal to l", "3.785 L"),
        ("2 cups to ml", "480 mL"), ("1 acre to m2", "4047 m²"), ("60 mph to km/h", "96.56 km/h"),
        ("10 m/s to kph", "36 km/h"), ("90 min to h", "1.5 h"), ("2 days to hours", "48 h"),
        ("1 week to days", "7 d"), ("1 GB to MB", "1000 MB"), ("1 GiB to MiB", "1024 MiB"),
        ("1024 B to KiB", "1 KiB"), ("180 deg to rad", "3.142 rad"), ("1 kWh to kJ", "3600 kJ"),
        ("1 atm to kPa", "101.3 kPa"), ("1 bar to psi", "14.5 psi"), ("1 kcal to cal", "1000 cal"),
        ("12 in in cm", "30.48 cm"), ("12 cm in in", "4.724 in"), ("5 km in km", "5 km"),
        ("12km in mi", "7.456 mi"), ("12 KM TO MI", "7.456 mi"), ("-40 f to c", "-40 °C"),
        ("1,000 m to km", "1 km"), ("1.5 miles per hour to km/h", "2.414 km/h"),
    ])
    func conversions(input: String, expected: String) {
        #expect(UnitConverter.convert(input)?.resultText == expected, "\(input)")
    }

    @Test(arguments: [
        "", "12", "12 km", "12 km in", "km in mi", "12 km in parsecs", "12 km to kg", "12 C to m",
        "twelve km to mi", "12 km mi", "in to cm", "1 e to km", "--5 m to km",
    ])
    func notAConversion(input: String) {
        #expect(UnitConverter.convert(input) == nil, "\(input)")
    }

    @Test func summaryNamesBothSides() throws {
        let conversion = try #require(UnitConverter.convert("12 km in mi"))
        #expect(conversion.summary == "12 km = 7.456 mi")
        #expect(conversion.category == .length)
    }

    @Test func everyRequiredCategoryHasUnits() {
        let present = Set(UnitConverter.table.map(\.category))
        #expect(present == Set(UnitConverter.Category.allCases))
        #expect(present.count == 11)
    }

    @Test func aliasesAreUnique() {
        var seen: [String: String] = [:]
        for def in UnitConverter.table {
            for name in def.names {
                #expect(name == name.lowercased(), "\(name) must be lowercase")
                if let other = seen[name] { Issue.record("alias \"\(name)\" is used by both \(other) and \(def.symbol)") }
                seen[name] = def.symbol
            }
        }
    }

    @Test func numberFormatting() {
        #expect(UnitConverter.format(7.45645) == "7.456")
        #expect(UnitConverter.format(21.1111) == "21.11")
        #expect(UnitConverter.format(1234567.89) == "1234568")
        #expect(UnitConverter.format(0.000123456) == "0.0001235")
        #expect(UnitConverter.format(100) == "100")
        #expect(UnitConverter.format(0) == "0")
        #expect(UnitConverter.format(-0.00001) == "-0.00001")
    }

    @Test func decimalCommaFollowsTheLocale() throws {
        let de = Locale(identifier: "de_DE"), us = Locale(identifier: "en_US")
        let kg = try #require(UnitConverter.convert("1,5 kg in lb", locale: de))
        #expect(kg.input == 1.5)
        #expect(kg.resultText == "3,307 lb")
        #expect(kg.summary == "1,5 kg = 3,307 lb")
        #expect(UnitConverter.convert("1.500 m in km", locale: de)?.resultText == "1,5 km")
        #expect(UnitConverter.leadingNumber("1.000,5 m", locale: de)?.0 == 1000.5)
        #expect(UnitConverter.convert("1,5 kg in lb", locale: us) == nil)      // not 15 kg
        #expect(UnitConverter.convert("1,000 m to km", locale: us)?.resultText == "1 km")
        #expect(UnitConverter.convert("1.5 kg in lb", locale: us)?.resultText == "3.307 lb")
        #expect(UnitConverter.format(7.45645, locale: de) == "7,456")
        #expect(UnitConverter.leadingNumber("-1,5 km", locale: de)?.0 == -1.5)
    }

    @Test func leadingNumber() throws {
        let (value, rest) = try #require(UnitConverter.leadingNumber("12.5km in mi"))
        #expect(value == 12.5)
        #expect(rest == "km in mi")
        #expect(UnitConverter.leadingNumber("km") == nil)
        #expect(UnitConverter.leadingNumber("-") == nil)
        #expect(UnitConverter.leadingNumber("2e3 m")?.0 == 2000)
        #expect(UnitConverter.leadingNumber("2e m")?.1 == "e m")
    }
}
