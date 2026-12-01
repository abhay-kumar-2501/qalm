import Foundation
import QalmCore
import Testing

/// Keeps `Tests/VerbSignatures.json` equal to what a feature really registers. Automations'
/// template test checks its rules against that file, so a renamed or reshaped verb fails here
/// first. The same file is copied into every owning feature's test target.
enum VerbSignatureSync {
    static func signature(_ verb: Verb) -> [String] {
        verb.parameters.map { parameter in
            let kind: String = switch parameter.kind {
            case .text: "text"
            case .number: "number"
            case .flag: "flag"
            case .choice: "choice"
            case .app: "app"
            case .file: "file"
            case .url: "url"
            case .duration: "duration"
            }
            return "\(parameter.name):\(kind)\(parameter.isRequired ? "" : "?")"
        }
    }

    /// `verbs` are the feature's registered verbs; `prefix` (`"launcher."`) selects its rows in the file.
    static func check(_ verbs: [Verb], prefix: String, sourceFile: String = #filePath) throws {
        let url = URL(fileURLWithPath: sourceFile).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("VerbSignatures.json")
        let table = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: url))
        for verb in verbs {
            #expect(table[verb.id] == signature(verb), "Tests/VerbSignatures.json is out of step with \(verb.id)")
        }
        let registered = Set(verbs.map(\.id))
        for id in table.keys where id.hasPrefix(prefix) {
            #expect(registered.contains(id), "Tests/VerbSignatures.json lists \(id), which is not registered")
        }
    }
}
