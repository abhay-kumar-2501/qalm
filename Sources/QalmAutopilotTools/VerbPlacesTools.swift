import Foundation
import QalmCore

// Feature verbs (3.7) and named places (10A.3).

// MARK: Verbs

/// Main-actor access to the verb registry for tools that run anywhere. Everything that touches
/// the registry is `@MainActor`; the one synchronous reader, `effectNow`, answers only when the
/// caller is already on the main thread (the engine asks for an effect class there) and says
/// "unknown" otherwise, which the tool turns into the strictest class.
final class VerbBridge: @unchecked Sendable {
    private let registry: any VerbRegistering
    init(_ registry: any VerbRegistering) { self.registry = registry }

    /// Features whose verbs Autopilot never calls: its own, and the rule engine (no loops).
    static let deniedFeatures: Set<FeatureID> = [.autopilot, .automations]

    @MainActor func verbs() -> [Verb] { registry.all.filter { !Self.deniedFeatures.contains($0.feature) } }

    @MainActor func verb(_ id: String) -> Verb? {
        guard let verb = registry.verb(id), !Self.deniedFeatures.contains(verb.feature) else { return nil }
        return verb
    }

    @MainActor func run(_ id: String, _ params: [String: VerbValue], taskID: TaskID) async -> VerbOutcome {
        guard verb(id) != nil else { return .failed("feature is off") }
        return await registry.run(id, params, context: VerbContext(initiator: .autopilot(taskID: taskID)))
    }

    nonisolated func onMainThread<T: Sendable>(_ body: @MainActor () -> T) -> T? {
        guard Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated { body() }
    }
}

enum VerbParamError: Error, Equatable { case invalid(String) }

enum VerbParams {
    /// Converts the model's JSON object to `VerbValue`s by each parameter's kind.
    static func convert(_ json: JSON, for verb: Verb, scope: AutopilotScope) throws -> [String: VerbValue] {
        guard let object = json.objectValue else { throw VerbParamError.invalid("params_json must be a JSON object") }
        var values: [String: VerbValue] = [:]
        let guardian = PathGuard(scope: scope)
        for (name, raw) in object {
            guard let parameter = verb.parameters.first(where: { $0.name == name }) else {
                throw VerbParamError.invalid("unknown parameter \(name)")
            }
            switch parameter.kind {
            case .text:
                guard let text = raw.stringValue else { throw VerbParamError.invalid("\(name) must be text") }
                values[name] = .text(text)
            case .number:
                guard let number = raw.doubleValue else { throw VerbParamError.invalid("\(name) must be a number") }
                values[name] = .number(number)
            case .flag:
                guard let flag = raw.boolValue else { throw VerbParamError.invalid("\(name) must be true or false") }
                values[name] = .flag(flag)
            case .choice:
                guard let choice = raw.stringValue else { throw VerbParamError.invalid("\(name) must be one of the choices") }
                values[name] = .choice(choice)
            case .app:
                guard let bundleID = raw.stringValue, !DeniedApps.isDenied(bundleID) else {
                    throw VerbParamError.invalid("\(name) must be an allowed app's bundle identifier")
                }
                values[name] = .app(bundleID: bundleID)
            case .file:
                guard let path = raw.stringValue, let url = guardian.resolve(path) else {
                    throw VerbParamError.invalid("\(name): \(PathGuard.outside)")
                }
                values[name] = .file(url)
            case .url:
                guard let url = URLsOpenTool.webURL(raw.stringValue) else { throw VerbParamError.invalid("\(name) must be an http or https address") }
                values[name] = .url(url)
            case .duration:
                guard let seconds = raw.doubleValue, seconds >= 0 else { throw VerbParamError.invalid("\(name) must be a number of seconds") }
                values[name] = .duration(seconds: seconds)
            }
        }
        return values
    }

    static func kindDescription(_ kind: VerbParameter.Kind) -> JSON {
        switch kind {
        case .text: ["type": "text"]
        case .number(let range): ["type": "number", "min": .double(range.lowerBound), "max": .double(range.upperBound)]
        case .flag: ["type": "flag"]
        case .choice(let options): ["type": "choice", "options": .array(options.map { .string($0) })]
        case .app: ["type": "app", "note": "bundle identifier"]
        case .file: ["type": "file", "note": "absolute path inside the allowed folders"]
        case .url: ["type": "url"]
        case .duration: ["type": "duration", "note": "seconds"]
        }
    }

    static func toolEffect(_ effect: VerbEffect) -> ToolEffect {
        switch effect {
        case .benign: .localReversible
        case .destructive: .destructive
        case .outward: .outward
        }
    }
}

struct VerbsListTool: AutopilotTool {
    let name = "verbs_list"
    let description = "List the feature actions verb_run can call, with their parameters. Call this before verb_run to learn the exact ids and parameters."
    let tier = AutopilotTier.directAPI
    let effect = ToolEffect.read
    let bridge: VerbBridge
    var inputSchema: JSON { Schema.object([]) }

    func describe(input: JSON) -> String { "List the available feature actions" }

    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        let rows: [JSON] = await MainActor.run {
            bridge.verbs().map { verb in
                ["id": .string(verb.id), "title": .string(verb.title),
                 "parameters": .array(verb.parameters.map {
                     ["name": .string($0.name), "title": .string($0.title), "required": .bool($0.isRequired),
                      "kind": VerbParams.kindDescription($0.kind)]
                 })]
            }
        }
        return ToolResult.json(["count": .int(Int64(rows.count)), "verbs": .array(rows)])
    }
}

struct VerbRunTool: AutopilotTool {
    let name = "verb_run"
    let description = "Run one feature action from verbs_list (for example control.setVolume, control.keepAwake, time.startTimer, windows.applyLayout) with its parameters. The action's own effect class decides whether the user is asked."
    let tier = AutopilotTier.directAPI
    let effect = ToolEffect.localReversible
    let bridge: VerbBridge
    var inputSchema: JSON {
        Schema.object([("verb", Schema.string("The verb id, for example control.setVolume.")),
                       ("params_json", Schema.string("The parameters as a JSON object in a string, for example {\"level\": 30}. Use {} for none."))])
    }

    private func parameters(_ input: JSON) -> JSON {
        (try? JSON.parse(ToolArgs(input).string("params_json") ?? "{}")) ?? [:]
    }

    func effect(for input: JSON) -> ToolEffect {
        guard let id = ToolArgs(input).string("verb") else { return effect }
        let json = parameters(input)
        // Off the main thread the registry cannot be read: assume the strictest verb class.
        let resolved: ToolEffect?? = bridge.onMainThread {
            guard let verb = bridge.verb(id) else { return nil }
            // Values that do not convert (a path outside the roots) run nowhere; the class stays the base one.
            let params = (try? VerbParams.convert(json, for: verb, scope: AutopilotScope(allowedRoots: [URL(fileURLWithPath: "/")]))) ?? [:]
            return VerbParams.toolEffect(verb.effect(params))
        }
        switch resolved {
        case .some(.some(let value)): return max(value, effect)
        case .some(.none): return effect
        case .none: return .outward
        }
    }

    func describe(input: JSON) -> String {
        let id = ToolArgs(input).string("verb") ?? "a verb"
        let title: String? = bridge.onMainThread { bridge.verb(id)?.title } ?? nil
        let params = parameters(input).objectValue ?? [:]
        let detail = params.keys.sorted().map { "\($0) = \(params[$0]?.encodedString ?? "")" }.joined(separator: ", ")
        return "Run \(title ?? id)\(detail.isEmpty ? "" : " (\(detail))")"
    }

    private enum Step: Sendable {
        case outcome(VerbOutcome)
        case problem(String)
    }

    @MainActor private static func execute(bridge: VerbBridge, id: String, json: JSON, scope: AutopilotScope, taskID: TaskID) async -> Step {
        guard let verb = bridge.verb(id) else { return .problem("the verb \(id) does not exist or its feature is off") }
        let params: [String: VerbValue]
        do { params = try VerbParams.convert(json, for: verb, scope: scope) } catch let VerbParamError.invalid(message) {
            return .problem(message)
        } catch { return .problem("the parameters could not be read") }
        let problems = verb.validate(params)
        guard problems.isEmpty else { return .problem(problems.joined(separator: "; ")) }
        return .outcome(await bridge.run(id, params, taskID: taskID))
    }

    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        guard let id = ToolArgs(input).string("verb") else { return ToolResult.fail("INVALID_INPUT", "verb is required") }
        guard let json = try? JSON.parse(ToolArgs(input).string("params_json") ?? "{}") else {
            return ToolResult.fail("INVALID_JSON", "params_json is not valid JSON")
        }
        switch await Self.execute(bridge: bridge, id: id, json: json, scope: scope.scope, taskID: scope.taskID) {
        case .problem(let message): return ToolResult.fail("INVALID_INPUT", message)
        case .outcome(.done(let message)): return ToolResult.json(["verb": .string(id), "done": true, "message": message.map { .string($0) } ?? .null])
        case .outcome(.failed(let reason)): return ToolResult.fail("VERB_FAILED", reason)
        case .outcome(.declined): return ToolResult.fail("DECLINED", "the action was declined")
        }
    }
}

// MARK: Named places

public struct AutopilotPlace: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case folder, file, url, playlist, app, contact
    }

    public var name: String
    public var kind: Kind
    /// A path, an address, a playlist name or URI, a bundle identifier or an email address.
    public var target: String
    public var id: String { name.lowercased() }

    public init(name: String, kind: Kind, target: String) {
        self.name = name
        self.kind = kind
        self.target = target
    }
}

public extension SettingKey where Value == [AutopilotPlace] {
    /// `autopilot.places`: the user-editable alias list (10A.3 Named places).
    static var autopilotPlaces: SettingKey<[AutopilotPlace]> { SettingKey("autopilot.places", default: []) }
}

public enum PlaceResolution: Equatable, Sendable {
    case match(AutopilotPlace)
    case ambiguous([AutopilotPlace])
    case unknown
}

public enum PlaceMatcher {
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An exact name (ignoring case and accents), else the one place whose name contains the
    /// words, else the candidates.
    public static func resolve(_ name: String, in places: [AutopilotPlace]) -> PlaceResolution {
        let wanted = fold(name)
        guard !wanted.isEmpty else { return .unknown }
        if let exact = places.first(where: { fold($0.name) == wanted }) { return .match(exact) }
        let partial = places.filter { fold($0.name).contains(wanted) || wanted.contains(fold($0.name)) }
        switch partial.count {
        case 0: return .unknown
        case 1: return .match(partial[0])
        default: return .ambiguous(partial)
        }
    }
}

/// The places list, read and written on the main actor.
struct PlacesAccess: Sendable {
    var all: @Sendable () async -> [AutopilotPlace]
    var save: @Sendable ([AutopilotPlace]) async -> Void
}

struct PlacesResolveTool: AutopilotTool {
    let name = "places_resolve"
    let description = "Look up a named place the user has defined (\"Project X\", \"the team doc\", \"my focus playlist\", \"my professor\"): a folder, file, URL, playlist, app or contact address. If it is unknown, ask the user with ask_user, then offer places_remember."
    let tier = AutopilotTier.directAPI
    let effect = ToolEffect.read
    let places: PlacesAccess
    var inputSchema: JSON { Schema.object([("name", Schema.string("The name as the user said it."))]) }

    func describe(input: JSON) -> String { "Look up the place \"\(ToolArgs(input).string("name") ?? "")\"" }

    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        guard let name = ToolArgs(input).string("name") else { return ToolResult.fail("INVALID_INPUT", "name is required") }
        func row(_ place: AutopilotPlace) -> JSON {
            var json: [String: JSON] = ["name": .string(place.name), "kind": .string(place.kind.rawValue), "target": .string(place.target)]
            if place.kind == .folder || place.kind == .file {
                json["inside_allowed_folders"] = .bool(PathGuard(scope: scope.scope).resolve(place.target) != nil)
            }
            return .object(json)
        }
        switch PlaceMatcher.resolve(name, in: await places.all()) {
        case .match(let place): return ToolResult.json(["status": "found", "place": row(place)])
        case .ambiguous(let candidates):
            return ToolResult.json(["status": "ambiguous", "candidates": .array(candidates.map(row)),
                                    "next": "Ask the user which one they mean with ask_user."])
        case .unknown:
            return ToolResult.json(["status": "unknown", "next": .string("Ask the user what \"\(name)\" means, then offer to remember it with places_remember.")])
        }
    }
}

struct PlacesRememberTool: AutopilotTool {
    let name = "places_remember"
    let description = "Remember a named place for next time, after the user told you what it is. The user is always asked to confirm, and sees the name and what it points to."
    let tier = AutopilotTier.directAPI
    let effect = ToolEffect.settings
    let places: PlacesAccess
    var inputSchema: JSON {
        Schema.object([("name", Schema.string("The name as the user says it, for example \"my professor\".")),
                       ("kind", Schema.string("What it points to.", values: AutopilotPlace.Kind.allCases.map(\.rawValue))),
                       ("target", Schema.string("Absolute path, http(s) URL, playlist name or spotify: URI, bundle identifier, or email address."))])
    }

    func describe(input: JSON) -> String {
        let args = ToolArgs(input)
        return "Remember \"\(args.string("name") ?? "")\" as the \(args.string("kind") ?? "place") \(args.string("target") ?? "")"
    }

    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        let args = ToolArgs(input)
        guard let name = args.string("name"), name.count <= 80,
              let kind = args.string("kind").flatMap(AutopilotPlace.Kind.init(rawValue:)),
              let target = args.string("target") else {
            return ToolResult.fail("INVALID_INPUT", "name, kind and target are required")
        }
        var stored = target
        switch kind {
        case .folder, .file:
            guard let url = PathGuard(scope: scope.scope).resolve(target) else { return ToolResult.fail("NOT_ALLOWED", PathGuard.outside) }
            stored = url.path
        case .url:
            guard let url = URLsOpenTool.webURL(target) else { return ToolResult.fail("INVALID_URL", "only http and https addresses can be remembered") }
            stored = url.absoluteString
        case .app:
            guard !DeniedApps.isDenied(target) else { return ToolResult.fail("DENIED", "\(target) is on the deny list") }
        case .contact:
            guard isPlausibleEmail(target) else { return ToolResult.fail("INVALID_INPUT", "a contact is remembered by email address") }
        case .playlist: break
        }
        var all = await places.all()
        let place = AutopilotPlace(name: name, kind: kind, target: stored)
        if let index = all.firstIndex(where: { $0.id == place.id }) { all[index] = place } else { all.append(place) }
        await places.save(all)
        return ToolResult.json(["remembered": .string(name), "kind": .string(kind.rawValue), "target": .string(stored)])
    }
}
