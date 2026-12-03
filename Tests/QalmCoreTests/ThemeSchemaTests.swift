import Foundation
import Testing
@testable import QalmCore

/// UI-PRD 3.10 and 8.3: the versioned theme schema. Decode v1, unknown keys ignored, missing
/// additive tokens defaulted, and a failing-contrast or malformed theme falls back to the default.
@Suite struct ThemeSchemaTests {
    static let minimalV1 = #"""
    {
      "schemaVersion": 1,
      "id": "dusk",
      "name": "Dusk",
      "futureToken": {"anything": [1, 2, 3]},
      "dark": {
        "base": "#0B0D14", "plateSolid": "#171A22", "well": "#06070B", "line": "#8A90A3",
        "textPrimary": "#F4F5FA", "textSecondary": "#C6CAD8", "textTertiary": "#A7ACBD",
        "accent": "#ABA3FF", "accentFill": "#6A55F5", "onAccent": "#FFFFFF",
        "series2": "#5CC8E8", "series3": "#C2B8A3",
        "normal": "#62D68C", "caution": "#F2B84B", "warning": 16748421,
        "sparkle": "#FFFFFF"
      },
      "light": {
        "base": "#F3F4F8", "plateSolid": "#FFFFFF", "well": "#E6E8EE", "line": "#6A7080",
        "textPrimary": "#0E1018", "textSecondary": "#363B4A", "textTertiary": "#4E5464",
        "accent": "#4A3AD0", "accentFill": "#5B47E8", "onAccent": "#FFFFFF",
        "series2": "#0E6C8A", "series3": "#6B6557",
        "normal": "#165E36", "caution": "#744E00", "warning": "#A8231C"
      }
    }
    """#

    @Test func decodesV1IgnoringUnknownKeysAndDefaultingTheRest() throws {
        let theme = try ThemeRegistry.decode(Data(Self.minimalV1.utf8))
        #expect(theme.schemaVersion == 1 && theme.id == "dusk" && theme.name == "Dusk")
        #expect(theme.dark.warning == 0xFF8F85)            // numbers are read too
        #expect(theme.dark.bodyOpacity == 0.80 && theme.light.bodyOpacity == 0.86)
        #expect(theme.light.plateTint == 0xFFFFFF && theme.dark.plateTint == 0x0B0D14)
        #expect(theme.dark.selectionOpacity == 0.30 && theme.light.selectionOpacity == 0.14)
        #expect(theme.dark.hairline == 0xFFFFFF && theme.light.hairline == 0x000000)
        #expect(theme.type == .standard && theme.shape == .standard && theme.motion == .standard)
        #expect(theme.labelCase == nil)
        #expect(theme.dark.accentSource == .fixed)
    }

    @Test func builtInThemesRoundTripThroughJSON() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for theme in ThemeRegistry.builtIn {
            let data = try encoder.encode(theme)
            let back = try JSONDecoder().decode(QalmTheme.self, from: data)
            #expect(back == theme, "\(theme.id)")
            #expect(try ThemeRegistry.decode(data) == theme)
            let json = String(decoding: data, as: UTF8.self)
            #expect(json.contains("\"schemaVersion\":1"))
            #expect(json.contains("\"base\":\"#"))          // colours are written as hex strings
        }
    }

    @Test func partialTablesKeepTheirDefaults() throws {
        var json = try #require(try JSONSerialization.jsonObject(with: Data(Self.minimalV1.utf8)) as? [String: Any])
        let title: [String: Any] = ["family": "pro", "size": 16, "lineHeight": 21, "weight": "bold",
                                    "tracking": 0, "tabular": false]
        json["type"] = ["title": title] as [String: Any]
        json["shape"] = ["frame": 30] as [String: Any]
        json["motion"] = ["fade": 0.2] as [String: Any]
        let theme = try ThemeRegistry.decode(JSONSerialization.data(withJSONObject: json))
        #expect(theme.type.spec(.title).size == 16 && theme.type.spec(.title).weight == .bold)
        #expect(theme.type.spec(.body) == QalmTheme.TypeTable.standard.spec(.body))
        #expect(theme.shape.frame == 30 && theme.shape.plate == 16)
        #expect(theme.motion.fade == 0.2 && theme.motion.select == QalmTheme.MotionTable.standard.select)
    }

    @Test func failingContrastFallsBackToTheDefault() throws {
        let bad = Self.minimalV1.replacingOccurrences(of: "\"textTertiary\": \"#A7ACBD\"",
                                                      with: "\"textTertiary\": \"#5A5D66\"")
        #expect(throws: ThemeError.self) { try ThemeRegistry.decode(Data(bad.utf8)) }
        #expect(ThemeRegistry.load(Data(bad.utf8)).id == ThemeRegistry.defaultID)
    }

    /// Review fix: out-of-range opacities must fall back, never trap in the compositing math.
    @Test func badOpacityFallsBackToTheDefault() throws {
        for (key, value) in [("bodyOpacity", "2"), ("plateOpacity", "-0.5"), ("selectionOpacity", "1.01")] {
            let json = Self.minimalV1.replacingOccurrences(of: "\"sparkle\": \"#FFFFFF\"",
                                                           with: "\"sparkle\": \"#FFFFFF\", \"\(key)\": \(value)")
            #expect(throws: ThemeError.self) { try ThemeRegistry.decode(Data(json.utf8)) }
            #expect(ThemeRegistry.load(Data(json.utf8)).id == ThemeRegistry.defaultID, "\(key) \(value)")
        }
        // The math itself clamps.
        #expect(QContrast.composite(0x0B0D14, opacity: 2, over: 0xFFFFFF) == 0x0B0D14)
        #expect(QContrast.composite(0x0B0D14, opacity: -1, over: 0xFFFFFF) == 0xFFFFFF)
        #expect(QContrast.composite(0x0B0D14, opacity: .nan, over: 0xFFFFFF) == 0xFFFFFF)
        var theme = ThemeRegistry.ion
        theme.dark.bodyOpacity = 2
        _ = ResolvedTheme(theme: theme, scheme: .dark).worstCase(.selection)   // no trap
        #expect(!ThemeValidation.structuralViolations(theme).isEmpty)
    }

    /// Review fix: a spring that never settles, or a negative duration, is rejected.
    @Test func badMotionTableIsRejected() throws {
        for motion in [#"{"settle": {"response": 0.3, "damping": 0}}"#, #"{"glide": {"response": -1, "damping": 0.9}}"#,
                       #"{"fade": -0.1}"#, #"{"level": -2}"#] {
            let json = Self.minimalV1.replacingOccurrences(of: "\"futureToken\"", with: "\"motion\": \(motion), \"futureToken\"")
            #expect(throws: ThemeError.self) { try ThemeRegistry.decode(Data(json.utf8)) }
            #expect(ThemeRegistry.load(Data(json.utf8)).id == ThemeRegistry.defaultID, "\(motion)")
        }
        for theme in ThemeRegistry.builtIn { #expect(ThemeValidation.structuralViolations(theme).isEmpty) }
    }

    @Test func malformedOrUnsupportedFallsBack() {
        let cases = [
            "not json",
            #"{"schemaVersion": 1, "id": "x"}"#,                                     // no palettes
            Self.minimalV1.replacingOccurrences(of: "\"schemaVersion\": 1", with: "\"schemaVersion\": 2"),
            Self.minimalV1.replacingOccurrences(of: "\"#0B0D14\"", with: "\"#0B0D1\""),  // bad hex
            Self.minimalV1.replacingOccurrences(of: "\"schemaVersion\": 1,", with: ""),  // no version
        ]
        for json in cases {
            #expect(ThemeRegistry.load(Data(json.utf8)).id == ThemeRegistry.defaultID, "\(json.prefix(40))")
        }
        #expect(throws: ThemeError.unsupportedSchema(2)) {
            try ThemeRegistry.decode(Data(cases[2].utf8))
        }
    }

    @Test func registryAndKeys() {
        #expect(ThemeRegistry.builtInIDs == ["ion", "sage", "system"])
        #expect(ThemeRegistry.defaultID == "ion")
        #expect(ThemeRegistry.theme(id: "nope").id == ThemeRegistry.defaultID)
        #expect(ThemeRegistry.system.dark.accentSource == .system && ThemeRegistry.system.light.accentSource == .system)
        #expect(Set(ThemeRegistry.builtIn.map(\.schemaVersion)) == [1])
        // Additive settings keys (UI-PRD 3.2.2); existing keys untouched.
        #expect(SettingKey<String>.appearanceTheme.name == "appearance.theme")
        #expect(SettingKey<String>.appearanceTheme.defaultValue == "ion")
        #expect(SettingKey<String>.appearanceMode.name == "appearance.mode")
        #expect(SettingKey<String>.appearanceMode.defaultValue == "system")
        #expect(SettingKey<Bool>.appearanceHaptics.name == "appearance.haptics")
        #expect(AppearanceMode(rawValue: "dark")?.scheme == .dark && AppearanceMode.system.scheme == nil)
        #expect(AppearanceSettingsMigration.retiredKeys.contains("appearance.theme") == false)
        #expect(AppearanceSettingsMigration.retiredKeys.contains("appearance.mode") == false)
    }

    @MainActor @Test func appearanceKeysPersistInTheSettingsFile() {
        let file = makeTempDirectory().appendingPathComponent("settings.json")
        let settings = SettingsStore(fileURL: file)
        #expect(settings.get(.appearanceTheme) == "ion" && settings.get(.appearanceMode) == "system")
        settings.set(.appearanceTheme, "sage")
        settings.set(.appearanceMode, "dark")
        settings.flush()
        let again = SettingsStore(fileURL: file)
        #expect(again.get(.appearanceTheme) == "sage" && again.get(.appearanceMode) == "dark")
    }

    @Test func migrateAcceptsOnlyV1() throws {
        #expect(try QalmTheme.migrate(from: ThemeRegistry.ion) == ThemeRegistry.ion)
        var future = ThemeRegistry.ion
        future.schemaVersion = 7
        #expect(throws: ThemeError.unsupportedSchema(7)) { try QalmTheme.migrate(from: future) }
    }
}
