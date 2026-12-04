import Foundation
import QalmCore

/// One validated step with what the engine keeps beside the Core plan step: its tool-set
/// profile and the blackboard keys it writes.
struct PlannedStep: Sendable, Equatable {
    var step: AutopilotPlanStep
    var toolset: String
    var produces: [String]
}

/// The engine, not the model, validates the plan (PRD 4.3, 6.1): every tool set exists, every
/// post-condition kind is known, effects are at least what the action class and the tool set
/// imply, every changing step has a post-condition, `judged` is refused where code can check the
/// step, folders are inside the allowed roots, and a step planned on a lower rung than necessary
/// is sent back once (V2-SPEC 10A.3 rule).
struct PlanValidator {
    enum Rejection: Error, Equatable {
        /// The once-only lower-rung send-back.
        case lowerRung(String)
        case invalid(String)

        var text: String {
            switch self {
            case .lowerRung(let s), .invalid(let s): s
            }
        }
    }

    /// Tools available on this Mac by name (registered and engine tools; vision ones only when
    /// screenshots are available).
    var tools: [String: any AutopilotTool]
    var visionAvailable: Bool
    var hasDirectTools: (String) -> Bool
    var resolveApp: (String) -> String?
    var appName: (String) -> String
    var allowedRoots: [URL]
    /// False once the lower-rung send-back was used, and on a re-plan that switches surface.
    var checkLowerRung: Bool

    /// `done` are steps already verified (a re-plan keeps them); `draft.steps` must be numbered
    /// from `done.count + 1`.
    func validate(_ draft: PlanDraft, done: [PlannedStep] = [], revision: Int = 0) -> Result<(AutopilotPlan, [PlannedStep]), Rejection> {
        let firstID = done.count + 1
        guard !draft.steps.isEmpty else { return .failure(.invalid("The plan needs at least one step.")) }
        guard done.count + draft.steps.count <= AutopilotPlan.maxSteps else {
            return .failure(.invalid("The plan has \(done.count + draft.steps.count) steps; at most \(AutopilotPlan.maxSteps) are allowed. Merge steps."))
        }
        let rootScope = AutopilotScope(allowedRoots: allowedRoots)
        var planned = done
        var lowerRung: String?
        for (offset, raw) in draft.steps.enumerated() {
            let expected = firstID + offset
            let label = "Step \(expected) (\(raw.title))"
            guard raw.id == expected else {
                return .failure(.invalid("Steps must be numbered in order from \(firstID); found id \(raw.id) where \(expected) belongs."))
            }
            guard Toolsets.exists(raw.toolset) else {
                return .failure(.invalid("\(label) names the tool set \(raw.toolset), which does not exist. Use one of: \(Toolsets.catalogue.joined(separator: ", "))."))
            }
            if raw.surface == .isolated {
                return .failure(.invalid("\(label) uses the isolated surface, which is not available."))
            }
            if (raw.surface == .vision || raw.toolset == "vision") && !visionAvailable {
                return .failure(.invalid("\(label) uses screenshots, which are not available (Screen Recording is off or screenshots are disabled). Plan without them."))
            }
            for dep in raw.dependsOn where dep < 1 || dep >= expected {
                return .failure(.invalid("\(label) depends on step \(dep); a step may depend only on earlier steps."))
            }
            let app = raw.app.map { resolveApp($0) ?? $0 }
            if checkLowerRung, lowerRung == nil, raw.surface == .ax || raw.surface == .vision, let app, hasDirectTools(app) {
                lowerRung = "\(label) is planned on the \(raw.surface.rawValue) surface, but direct-API tools exist for \(appName(app)). Re-plan it on the native surface."
            }
            let actionClass = raw.actionClass ?? ActionClassEffects.defaultClass(for: raw.effect)
            let implied = ActionClassEffects.minimumEffect(for: actionClass)
            guard raw.effect >= implied else {
                return .failure(.invalid("\(label) declares effect \(raw.effect.rawValue), but \(actionClass.rawValue) is at least \(implied.rawValue)."))
            }
            let members = tools.values.filter { Toolsets.contains(raw.toolset, tool: $0.name) }
            if let least = members.map(\.effect).min(), raw.effect < least {
                return .failure(.invalid("\(label) declares effect \(raw.effect.rawValue), but every tool in \(raw.toolset) is at least \(least.rawValue)."))
            }
            if raw.effect >= .localReversible && raw.effect != .blocked && raw.postcondition == nil {
                return .failure(.invalid("\(label) changes something but has no postcondition. Give it one the engine can check."))
            }
            if let condition = raw.postcondition {
                let unknown = condition.kinds.subtracting(PlannerPrompt.postconditionKinds)
                guard unknown.isEmpty else {
                    return .failure(.invalid("\(label) uses unknown postcondition kinds: \(unknown.sorted().joined(separator: ", "))."))
                }
                let changing = members.filter { $0.effect >= .localReversible && $0.effect < .blocked }
                if case .judged = condition, !changing.isEmpty,
                   changing.allSatisfy({ !$0.supportedPostconditions.subtracting(["judged"]).isEmpty }) {
                    let kinds = Set(changing.flatMap(\.supportedPostconditions)).subtracting(["judged"]).sorted()
                    return .failure(.invalid("\(label) uses judged, but the engine can check this tool set with: \(kinds.joined(separator: ", "))."))
                }
            }
            let tier: AutopilotTier = switch raw.surface {
            case .ax: .accessibility
            case .vision: .vision
            case .web: .web
            default: raw.toolset == "ax" ? .accessibility : raw.toolset == "vision" ? .vision : .directAPI
            }
            planned.append(PlannedStep(
                step: AutopilotPlanStep(id: expected, title: raw.title, app: app, tier: tier, effect: raw.effect,
                                        asksConfirmation: raw.effect.needsConfirmation || raw.effect == .blocked,
                                        surface: raw.surface, actionClass: actionClass, dependsOn: raw.dependsOn,
                                        postcondition: raw.postcondition, site: raw.site),
                toolset: raw.toolset, produces: raw.produces))
        }
        if let lowerRung { return .failure(.lowerRung(lowerRung)) }

        var folders: [URL] = []
        for url in draft.commitments.folders {
            guard rootScope.allows(url) else {
                return .failure(.invalid("\((url.path as NSString).abbreviatingWithTildeInPath) is outside the folders a background task may use."))
            }
            folders.append(url)
        }
        var commitments = draft.commitments
        commitments.folders = folders
        commitments.actionClasses.formUnion(planned.compactMap(\.step.actionClass))
        let steps = planned.map(\.step)
        let apps = Set(steps.compactMap(\.app))
        let sites = commitments.sites.union(steps.compactMap(\.site))
        let maxEffect = steps.map(\.effect).filter { $0 != .blocked }.max() ?? .read
        let scope = AutopilotScope(apps: apps, folders: folders, maxEffect: maxEffect, allowedRoots: allowedRoots,
                                   sites: sites, commitments: commitments)
        return .success((AutopilotPlan(steps: steps, scope: scope, assumptions: draft.assumptions, commitments: commitments,
                                       budgetProfile: draft.budgetProfile, revision: revision), planned))
    }
}
