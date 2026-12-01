import Foundation
import QalmCore
import Testing
@testable import QalmAutomations

/// Every template action must name a verb that a feature really registers, with its real parameter
/// names and kinds. The registered shapes are in `Tests/VerbSignatures.json`; each owning feature's
/// test target checks that file against its real registration, so the two cannot drift apart.
struct TemplateVerbTests {
    private struct Parameter { var name: String; var kind: String; var required: Bool }

    private static func table() throws -> [String: [Parameter]] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("VerbSignatures.json")
        let raw = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: url))
        return raw.mapValues { rows in
            rows.map { row in
                let optional = row.hasSuffix("?")
                let parts = (optional ? String(row.dropLast()) : row).split(separator: ":").map(String.init)
                return Parameter(name: parts[0], kind: parts[1], required: !optional)
            }
        }
    }

    private static func kind(of value: VerbValue) -> String {
        switch value {
        case .text: "text"
        case .number: "number"
        case .flag: "flag"
        case .choice: "choice"
        case .app: "app"
        case .file: "file"
        case .url: "url"
        case .duration: "duration"
        }
    }

    @Test func everyTemplateActionNamesARealVerbWithItsRealParameters() throws {
        let verbs = try Self.table()
        for template in RuleTemplates.all {
            for action in template.makeRule().actions {
                let name = "\(template.id): \(action.verb)"
                let signature = try #require(verbs[action.verb], "\(name) is not a registered verb")
                let known = Set(signature.map(\.name))
                for (key, value) in action.params {
                    #expect(known.contains(key), "\(name) has no parameter \(key)")
                    if let parameter = signature.first(where: { $0.name == key }) {
                        #expect(parameter.kind == Self.kind(of: value), "\(name).\(key) should be \(parameter.kind)")
                    }
                }
                // A required parameter is either given or left for the user to fill in: never absent.
                for parameter in signature where parameter.required {
                    #expect(action.params[parameter.name] != nil, "\(name) leaves out required \(parameter.name)")
                }
            }
        }
    }

    @Test func theTemplatesUseTheVerbsOfTheOwningFeatures() throws {
        func verbs(_ id: String) -> [String] { RuleTemplates.template(id)!.makeRule().actions.map(\.verb) }
        #expect(verbs("lowBattery") == ["control.setDim", "ambient.alert"])
        #expect(verbs("deskMode") == ["windows.applyLayout"])
        #expect(verbs("airpods") == ["control.setOutputDevice"])
        #expect(verbs("micInUse") == ["ambient.alert"])
        #expect(verbs("homeWiFi") == ["launcher.openApp"])
        #expect(verbs("idleKeepAwake") == ["control.keepAwakeOff"])
        #expect(verbs("wrapUp") == ["ambient.alert", "time.startTimer"])
    }
}
