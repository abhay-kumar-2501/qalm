import Foundation

/// Unit conversion for queries of the form `<number> <unit> (in|to) <unit>`, built on Foundation
/// `Measurement`. No currency (it needs network).
enum UnitConverter {
    enum Category: String, CaseIterable, Sendable {
        case length, mass, temperature, volume, area, speed, duration, data, angle, energy, pressure
    }

    struct UnitDef: @unchecked Sendable {
        let category: Category
        let symbol: String          // shown in results, e.g. "mi", "°C"
        let unit: Dimension
        let names: [String]         // lowercase aliases, whitespace-normalised
    }

    struct Conversion: Equatable {
        let input: Double
        let fromSymbol: String
        let toSymbol: String
        let output: Double
        let category: Category

        /// "7.456 mi"
        var resultText: String { "\(UnitConverter.format(output)) \(toSymbol)" }
        /// "12 km = 7.456 mi"
        var summary: String { "\(UnitConverter.format(input)) \(fromSymbol) = \(resultText)" }
    }

    /// Parses and converts. nil when the text is not a conversion, a unit is unknown, or the
    /// two units measure different things.
    static func convert(_ text: String) -> Conversion? {
        guard text.utf8.count <= 120 else { return nil }
        guard let (value, rest) = leadingNumber(text) else { return nil }
        let tokens = rest.split(whereSeparator: { $0.isWhitespace }).map { String($0) }
        guard tokens.count >= 3 else { return nil }
        for (index, token) in tokens.enumerated() where index > 0 && index < tokens.count - 1 {
            let lower = token.lowercased()
            guard lower == "in" || lower == "to" else { continue }
            let left = tokens[..<index].joined(separator: " ")
            let right = tokens[(index + 1)...].joined(separator: " ")
            guard let from = lookup(left), let to = lookup(right), from.category == to.category else { continue }
            let output = Measurement(value: value, unit: from.unit).converted(to: to.unit).value
            guard output.isFinite else { return nil }
            return Conversion(input: value, fromSymbol: from.symbol, toSymbol: to.symbol,
                              output: output, category: from.category)
        }
        return nil
    }

    static func lookup(_ name: String) -> UnitDef? {
        let key = name.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return index[key]
    }

    /// Four significant figures for small values, whole numbers for large ones, trailing zeros trimmed:
    /// 7.45645 -> "7.456", 21.111 -> "21.11", 1234567.8 -> "1234568".
    static func format(_ value: Double) -> String {
        if value == 0 { return "0" }
        let magnitude = abs(value)
        if magnitude >= 1e15 || magnitude < 1e-9 { return String(format: "%.4g", value) }
        let decimals = min(max(0, 3 - Int(floor(log10(magnitude)))), 10)
        var text = String(format: "%.\(decimals)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text == "-0" ? "0" : text
    }

    /// A leading decimal number (optional sign, digits, optional fraction, optional exponent)
    /// and the remaining text.
    static func leadingNumber(_ text: String) -> (Double, String)? {
        let chars = Array(text.trimmingCharacters(in: .whitespaces))
        var i = 0
        if i < chars.count, chars[i] == "-" || chars[i] == "+" { i += 1 }
        let digitsStart = i
        var sawDigit = false, sawDot = false
        while i < chars.count, chars[i].isASCII {
            if chars[i].isNumber { sawDigit = true; i += 1 }
            else if chars[i] == ".", !sawDot { sawDot = true; i += 1 }
            else if chars[i] == ",", sawDigit, i + 1 < chars.count, chars[i + 1].isNumber, !sawDot { i += 1 }
            else { break }
        }
        guard sawDigit, i > digitsStart else { return nil }
        // Exponent only when digits follow, so "2e" stays a unit.
        if i < chars.count, chars[i] == "e" || chars[i] == "E" {
            var k = i + 1
            if k < chars.count, chars[k] == "-" || chars[k] == "+" { k += 1 }
            if k < chars.count, chars[k].isASCII, chars[k].isNumber {
                while k < chars.count, chars[k].isASCII, chars[k].isNumber { k += 1 }
                i = k
            }
        }
        let numberText = String(chars[0..<i]).replacingOccurrences(of: ",", with: "")
        guard let value = Double(numberText), value.isFinite else { return nil }
        return (value, String(chars[i...]))
    }

    // MARK: Unit table

    private static let index: [String: UnitDef] = {
        var map: [String: UnitDef] = [:]
        for def in table { for name in def.names { map[name] = def } }
        return map
    }()

    /// Every definition; exposed to tests to check alias uniqueness.
    static let table: [UnitDef] = {
        func def(_ category: Category, _ symbol: String, _ unit: Dimension, _ names: [String]) -> UnitDef {
            UnitDef(category: category, symbol: symbol, unit: unit, names: names)
        }
        let day = UnitDuration(symbol: "d", converter: UnitConverterLinear(coefficient: 86_400))
        let week = UnitDuration(symbol: "wk", converter: UnitConverterLinear(coefficient: 604_800))
        let wattHour = UnitEnergy(symbol: "Wh", converter: UnitConverterLinear(coefficient: 3_600))
        let atmosphere = UnitPressure(symbol: "atm", converter: UnitConverterLinear(coefficient: 101_325))
        let feetPerSecond = UnitSpeed(symbol: "ft/s", converter: UnitConverterLinear(coefficient: 0.3048))
        return [
            // Length
            def(.length, "m", UnitLength.meters, ["m", "meter", "meters", "metre", "metres"]),
            def(.length, "km", UnitLength.kilometers, ["km", "kilometer", "kilometers", "kilometre", "kilometres"]),
            def(.length, "cm", UnitLength.centimeters, ["cm", "centimeter", "centimeters", "centimetre", "centimetres"]),
            def(.length, "mm", UnitLength.millimeters, ["mm", "millimeter", "millimeters", "millimetre", "millimetres"]),
            def(.length, "mi", UnitLength.miles, ["mi", "mile", "miles"]),
            def(.length, "yd", UnitLength.yards, ["yd", "yds", "yard", "yards"]),
            def(.length, "ft", UnitLength.feet, ["ft", "foot", "feet"]),
            def(.length, "in", UnitLength.inches, ["in", "inch", "inches", "\""]),
            def(.length, "nmi", UnitLength.nauticalMiles, ["nmi", "nautical mile", "nautical miles"]),
            // Mass
            def(.mass, "kg", UnitMass.kilograms, ["kg", "kilogram", "kilograms", "kilo", "kilos"]),
            def(.mass, "g", UnitMass.grams, ["g", "gram", "grams"]),
            def(.mass, "mg", UnitMass.milligrams, ["mg", "milligram", "milligrams"]),
            def(.mass, "lb", UnitMass.pounds, ["lb", "lbs", "pound", "pounds"]),
            def(.mass, "oz", UnitMass.ounces, ["oz", "ounce", "ounces"]),
            def(.mass, "st", UnitMass.stones, ["st", "stone", "stones"]),
            def(.mass, "t", UnitMass.metricTons, ["tonne", "tonnes", "metric ton", "metric tons"]),
            // Temperature
            def(.temperature, "°C", UnitTemperature.celsius, ["c", "°c", "celsius", "degrees celsius", "degree celsius", "deg c"]),
            def(.temperature, "°F", UnitTemperature.fahrenheit, ["f", "°f", "fahrenheit", "degrees fahrenheit", "degree fahrenheit", "deg f"]),
            def(.temperature, "K", UnitTemperature.kelvin, ["k", "kelvin", "kelvins"]),
            // Volume
            def(.volume, "L", UnitVolume.liters, ["l", "liter", "liters", "litre", "litres"]),
            def(.volume, "mL", UnitVolume.milliliters, ["ml", "milliliter", "milliliters", "millilitre", "millilitres"]),
            def(.volume, "gal", UnitVolume.gallons, ["gal", "gallon", "gallons"]),
            def(.volume, "qt", UnitVolume.quarts, ["qt", "quart", "quarts"]),
            def(.volume, "pt", UnitVolume.pints, ["pt", "pint", "pints"]),
            def(.volume, "cup", UnitVolume.cups, ["cup", "cups"]),
            def(.volume, "fl oz", UnitVolume.fluidOunces, ["fl oz", "floz", "fluid ounce", "fluid ounces"]),
            def(.volume, "tbsp", UnitVolume.tablespoons, ["tbsp", "tablespoon", "tablespoons"]),
            def(.volume, "tsp", UnitVolume.teaspoons, ["tsp", "teaspoon", "teaspoons"]),
            // Area
            def(.area, "m²", UnitArea.squareMeters, ["m2", "m²", "sqm", "sq m", "square meter", "square meters", "square metre", "square metres"]),
            def(.area, "km²", UnitArea.squareKilometers, ["km2", "km²", "sq km", "square kilometer", "square kilometers"]),
            def(.area, "cm²", UnitArea.squareCentimeters, ["cm2", "cm²", "sq cm", "square centimeter", "square centimeters"]),
            def(.area, "ha", UnitArea.hectares, ["ha", "hectare", "hectares"]),
            def(.area, "ac", UnitArea.acres, ["ac", "acre", "acres"]),
            def(.area, "ft²", UnitArea.squareFeet, ["ft2", "ft²", "sqft", "sq ft", "square foot", "square feet"]),
            def(.area, "mi²", UnitArea.squareMiles, ["mi2", "mi²", "sq mi", "square mile", "square miles"]),
            def(.area, "in²", UnitArea.squareInches, ["in2", "in²", "sq in", "square inch", "square inches"]),
            def(.area, "yd²", UnitArea.squareYards, ["yd2", "yd²", "sq yd", "square yard", "square yards"]),
            // Speed
            def(.speed, "m/s", UnitSpeed.metersPerSecond, ["m/s", "mps", "meters per second", "metres per second"]),
            def(.speed, "km/h", UnitSpeed.kilometersPerHour, ["km/h", "kmh", "kph", "kmph", "kilometers per hour", "kilometres per hour"]),
            def(.speed, "mph", UnitSpeed.milesPerHour, ["mph", "mi/h", "miles per hour"]),
            def(.speed, "kn", UnitSpeed.knots, ["kn", "kt", "kts", "knot", "knots"]),
            def(.speed, "ft/s", feetPerSecond, ["ft/s", "fps", "feet per second"]),
            // Duration
            def(.duration, "s", UnitDuration.seconds, ["s", "sec", "secs", "second", "seconds"]),
            def(.duration, "ms", UnitDuration.milliseconds, ["ms", "millisecond", "milliseconds"]),
            def(.duration, "min", UnitDuration.minutes, ["min", "mins", "minute", "minutes"]),
            def(.duration, "h", UnitDuration.hours, ["h", "hr", "hrs", "hour", "hours"]),
            def(.duration, "d", day, ["d", "day", "days"]),
            def(.duration, "wk", week, ["wk", "wks", "week", "weeks"]),
            // Data size (decimal and binary)
            def(.data, "bit", UnitInformationStorage.bits, ["bit", "bits"]),
            def(.data, "B", UnitInformationStorage.bytes, ["b", "byte", "bytes"]),
            def(.data, "KB", UnitInformationStorage.kilobytes, ["kb", "kilobyte", "kilobytes"]),
            def(.data, "MB", UnitInformationStorage.megabytes, ["mb", "megabyte", "megabytes"]),
            def(.data, "GB", UnitInformationStorage.gigabytes, ["gb", "gigabyte", "gigabytes"]),
            def(.data, "TB", UnitInformationStorage.terabytes, ["tb", "terabyte", "terabytes"]),
            def(.data, "PB", UnitInformationStorage.petabytes, ["pb", "petabyte", "petabytes"]),
            def(.data, "KiB", UnitInformationStorage.kibibytes, ["kib", "kibibyte", "kibibytes"]),
            def(.data, "MiB", UnitInformationStorage.mebibytes, ["mib", "mebibyte", "mebibytes"]),
            def(.data, "GiB", UnitInformationStorage.gibibytes, ["gib", "gibibyte", "gibibytes"]),
            def(.data, "TiB", UnitInformationStorage.tebibytes, ["tib", "tebibyte", "tebibytes"]),
            // Angle
            def(.angle, "°", UnitAngle.degrees, ["deg", "degree", "degrees", "°"]),
            def(.angle, "rad", UnitAngle.radians, ["rad", "radian", "radians"]),
            def(.angle, "grad", UnitAngle.gradians, ["grad", "gradian", "gradians"]),
            def(.angle, "rev", UnitAngle.revolutions, ["rev", "revolution", "revolutions", "turn", "turns"]),
            def(.angle, "′", UnitAngle.arcMinutes, ["arcmin", "arcminute", "arcminutes"]),
            def(.angle, "″", UnitAngle.arcSeconds, ["arcsec", "arcsecond", "arcseconds"]),
            // Energy
            def(.energy, "J", UnitEnergy.joules, ["j", "joule", "joules"]),
            def(.energy, "kJ", UnitEnergy.kilojoules, ["kj", "kilojoule", "kilojoules"]),
            def(.energy, "cal", UnitEnergy.calories, ["cal", "calorie", "calories"]),
            def(.energy, "kcal", UnitEnergy.kilocalories, ["kcal", "kilocalorie", "kilocalories"]),
            def(.energy, "Wh", wattHour, ["wh", "watt hour", "watt hours"]),
            def(.energy, "kWh", UnitEnergy.kilowattHours, ["kwh", "kilowatt hour", "kilowatt hours"]),
            // Pressure
            def(.pressure, "Pa", UnitPressure.newtonsPerMetersSquared, ["pa", "pascal", "pascals"]),
            def(.pressure, "hPa", UnitPressure.hectopascals, ["hpa", "hectopascal", "hectopascals"]),
            def(.pressure, "kPa", UnitPressure.kilopascals, ["kpa", "kilopascal", "kilopascals"]),
            def(.pressure, "bar", UnitPressure.bars, ["bar", "bars"]),
            def(.pressure, "mbar", UnitPressure.millibars, ["mbar", "millibar", "millibars"]),
            def(.pressure, "psi", UnitPressure.poundsForcePerSquareInch, ["psi"]),
            def(.pressure, "atm", atmosphere, ["atm", "atmosphere", "atmospheres"]),
            def(.pressure, "mmHg", UnitPressure.millimetersOfMercury, ["mmhg"]),
            def(.pressure, "inHg", UnitPressure.inchesOfMercury, ["inhg"]),
        ]
    }()
}
