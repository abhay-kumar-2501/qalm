import Foundation
import QalmCore

/// Plan pinning (PRD 8.4): before any untrusted content is read, the engine freezes the plan's
/// commitments (action classes, recipients, sites, folders, at most N outward actions, spend
/// `none`) from the user's words and trusted stores. After that, untrusted input cannot enlarge
/// what the task may do: a re-plan or a call that needs more is a scope widening, which stops
/// and asks with where the new value came from, and which no grant covers.
public enum Commitments {
    /// Predicates an open-ended task declares instead of a list (PRD 8.4).
    public enum RecipientPredicate: String, Sendable, CaseIterable {
        /// "Reply only to the original senders": a reply tool's recipient, trusted by construction.
        case replyToSender
        /// Anyone in the user's contacts.
        case contacts
    }

    /// What the trusted stores know, for pinning and checking.
    public struct Trust: Sendable {
        /// True when the text is part of the user's words (or their answers).
        public var isUserText: @Sendable (String) -> Bool
        /// True when an address is a contact, a confirmed place or listed by a grant.
        public var isTrustedAddress: @Sendable (String) -> Bool
        /// Addresses of the contacts a name the user typed refers to.
        public var addressesForName: @Sendable (String) -> [String]
        /// True when a short value is whole words of the user's text ("Sam"); a name pins only
        /// with this and a contact behind it.
        public var isUserWord: @Sendable (String) -> Bool
        /// True when the user typed a public suffix as its own token (".com", "co.uk").
        public var isUserSuffix: @Sendable (String) -> Bool

        public init(isUserText: @escaping @Sendable (String) -> Bool,
                    isTrustedAddress: @escaping @Sendable (String) -> Bool = { _ in false },
                    addressesForName: @escaping @Sendable (String) -> [String] = { _ in [] },
                    isUserWord: @escaping @Sendable (String) -> Bool = { _ in false },
                    isUserSuffix: @escaping @Sendable (String) -> Bool = { _ in false }) {
            self.isUserText = isUserText
            self.isTrustedAddress = isTrustedAddress
            self.addressesForName = addressesForName
            self.isUserWord = isUserWord
            self.isUserSuffix = isUserSuffix
        }
    }

    /// Pins a first plan's commitments. Recipients and sites the user never named and no trusted
    /// store vouches for are dropped (the planner sees only the user's words, so such a value is
    /// a guess); using one later is a widening. Every outward step counts toward `maxOutward`.
    /// Spend is always none in v3. Returns the pinned set and what was dropped, for the log.
    public static func pin(_ proposed: PlanCommitments, steps: [AutopilotPlanStep], trust: Trust) -> (PlanCommitments, dropped: [String]) {
        var pinned = proposed
        var dropped: [String] = []
        pinned.recipients = proposed.recipients.filter { r in
            let ok = trust.isUserText(r) || (r.contains("@") && trust.isTrustedAddress(r.lowercased()))
                || (!r.contains("@") && trust.isUserWord(r) && !trust.addressesForName(r).isEmpty)
            if !ok { dropped.append("recipient \(r)") }
            return ok
        }
        // A site pins as its registrable domain, and only when the user named that domain, or its
        // own label together with its public suffix: "amazon" and ".co.uk" pin amazon.co.uk; a
        // bare "amazon" pins nothing (the planner guessed the suffix), never amazon.evil.ru.
        pinned.sites = Set(proposed.sites.compactMap { site -> String? in
            let domain = Domains.registrable(site)
            let label = Domains.label(ofRegistrable: domain)
            let suffix = String(domain.dropFirst(label.count + 1))
            let ok = trust.isUserText(domain)
                || (!label.isEmpty && !suffix.isEmpty && trust.isUserText(label) && trust.isUserSuffix(suffix))
            if !ok { dropped.append("site \(site)") }
            return ok ? domain : nil
        })
        if let rule = proposed.recipientRule, RecipientPredicate(rawValue: rule) == nil {
            pinned.recipientRule = nil
            dropped.append("recipient rule \(rule)")
        }
        let outwardSteps = steps.filter { $0.effect == .outward }.count
        pinned.maxOutwardActions = max(proposed.maxOutwardActions, outwardSteps)
        if outwardSteps == 0 { pinned.maxOutwardActions = 0 }
        return (pinned, dropped)
    }

    /// One way a call or a re-plan reaches past the pinned commitments.
    public struct Widening: Sendable, Equatable {
        /// "New recipient: bob@evil.example".
        public var line: String
        /// Where the new value came from ("from mail: Invoice", "from the planner").
        public var provenance: String?
        /// The value came from untrusted content (shown in the caution colour).
        public var tainted: Bool

        public init(line: String, provenance: String? = nil, tainted: Bool = false) {
            self.line = line
            self.provenance = provenance
            self.tainted = tainted
        }

        public var text: String { provenance.map { "\(line) (\($0))" } ?? line }
    }

    /// A re-plan against the pinned commitments and the current plan (PRD 8.4): new outward or
    /// destructive steps, recipients, sites, folders, action classes of a higher effect, or more
    /// outward actions. Read and local-reversible changes are free. `provenance` names where a
    /// value came from when untrusted content holds it.
    public static func widenings(pinned: PlanCommitments, oldSteps: [AutopilotPlanStep], new: PlanCommitments,
                                 newSteps: [AutopilotPlanStep], trust: Trust,
                                 provenance: (String) -> String?) -> [Widening] {
        var out: [Widening] = []
        func add(_ line: String, value: String) {
            let source = provenance(value)
            out.append(Widening(line: line, provenance: source.map { "from \($0)" } ?? "from the planner", tainted: source != nil))
        }
        let oldKeys = Set(oldSteps.filter { $0.effect >= .destructive }.map { stepKey($0) })
        for step in newSteps where (step.effect == .outward || step.effect == .destructive) && !oldKeys.contains(stepKey(step)) {
            out.append(Widening(line: "New \(step.effect == .outward ? "outward" : "destructive") step: \(step.title)",
                                provenance: "from the planner"))
        }
        let pinnedRecipients = Set(pinned.recipients.map { $0.lowercased() })
        for r in new.recipients where !pinnedRecipients.contains(r.lowercased()) && !covered(r, pinned: pinned, trust: trust) {
            add("New recipient: \(r)", value: r)
        }
        // Both sides as registrable domains: older plans stored pinned sites as written.
        let pinnedSites = Set(pinned.sites.map(Domains.registrable))
        for site in new.sites.sorted() where !pinnedSites.contains(Domains.registrable(site)) { add("New site: \(site)", value: site) }
        for folder in new.folders where !pinned.folders.isEmpty && !pinned.folders.contains(where: { PolicyGate.isInside(folder, $0) }) {
            add("New folder: \((folder.path as NSString).abbreviatingWithTildeInPath)", value: folder.path)
        }
        for c in new.actionClasses.subtracting(pinned.actionClasses).sorted(by: { $0.rawValue < $1.rawValue })
        where ActionClassEffects.minimumEffect(for: c) >= .destructive {
            out.append(Widening(line: "New action: \(c.rawValue)", provenance: "from the planner"))
        }
        if new.maxOutwardActions > pinned.maxOutwardActions {
            out.append(Widening(line: "More outward actions: \(new.maxOutwardActions) instead of \(pinned.maxOutwardActions)",
                                provenance: "from the planner"))
        }
        if let rule = new.recipientRule, rule != pinned.recipientRule, rule != "none" {
            out.append(Widening(line: "New recipient rule: \(rule)", provenance: "from the planner"))
        }
        return out
    }

    /// The pinned set after the user allowed a widening: the union.
    public static func merged(_ pinned: PlanCommitments, _ new: PlanCommitments) -> PlanCommitments {
        var out = pinned
        out.actionClasses.formUnion(new.actionClasses)
        for r in new.recipients where !out.recipients.contains(where: { $0.lowercased() == r.lowercased() }) { out.recipients.append(r) }
        out.sites.formUnion(new.sites)
        for f in new.folders where !out.folders.contains(f) { out.folders.append(f) }
        out.maxOutwardActions = max(out.maxOutwardActions, new.maxOutwardActions)
        if out.recipientRule == nil { out.recipientRule = new.recipientRule }
        return out
    }

    /// A call against the pinned commitments (PRD 8.4): an outward or destructive class the plan
    /// did not commit to, a recipient that is neither committed nor covered by the predicate, a
    /// site outside the committed ones, or one outward action too many. Nil when it fits.
    public static func check(_ request: GrantRequest, effect: ToolEffect, pinned: PlanCommitments, outwardSoFar: Int,
                             trust: Trust, provenance: (String) -> String?) -> [Widening] {
        var out: [Widening] = []
        // Pinning binds the outward classes a tool declares. An Accessibility press classed
        // outward by its label (`submit.form`, `outward.other`) is a lexicon guess: it confirms
        // with the exact control instead.
        guard effect == .outward, !lexiconClasses.contains(request.actionClass) else { return out }
        if !pinned.actionClasses.contains(request.actionClass) {
            out.append(Widening(line: "\(request.actionClass.title) (\(request.actionClass.rawValue)) is not in the plan", provenance: nil))
        }
        for r in request.recipients where !covered(r, pinned: pinned, trust: trust, replyToSender: request.replyToSender) {
            let source = provenance(r)
            out.append(Widening(line: "New recipient: \(r)", provenance: source.map { "from \($0)" } ?? "not in your words",
                                tainted: source != nil))
        }
        let pinnedSites = Set(pinned.sites.map(Domains.registrable))
        for site in request.sites where !pinnedSites.contains(Domains.registrable(site)) {
            let source = provenance(site)
            out.append(Widening(line: "New site: \(site)", provenance: source.map { "from \($0)" }, tainted: source != nil))
        }
        if outwardSoFar >= pinned.maxOutwardActions {
            out.append(Widening(line: "More outward actions than the plan's \(pinned.maxOutwardActions)", provenance: nil))
        }
        return out
    }

    /// Classes the engine assigns from a control's label rather than from a tool's declaration.
    static let lexiconClasses: Set<ActionClass> = [.submitForm, .outwardOther, .networkFetch]

    /// True when the pinned commitments cover a recipient: listed (address, or a name the user
    /// typed that resolves to it in contacts), or allowed by the predicate.
    static func covered(_ recipient: String, pinned: PlanCommitments, trust: Trust, replyToSender: Bool = false) -> Bool {
        let r = recipient.lowercased()
        for committed in pinned.recipients {
            let c = committed.lowercased()
            if c == r { return true }
            if !c.contains("@"), trust.addressesForName(committed).map({ $0.lowercased() }).contains(r) { return true }
        }
        switch pinned.recipientRule.flatMap(RecipientPredicate.init(rawValue:)) {
        case .replyToSender?: return replyToSender
        case .contacts?: return trust.isTrustedAddress(r)
        case nil: return false
        }
    }

    static func stepKey(_ step: AutopilotPlanStep) -> String {
        "\(step.effect.rawValue)|\(step.actionClass?.rawValue ?? "")|\(step.app ?? "")"
    }
}

/// Registrable domains (eTLD+1) for site pinning. A small built-in list of multi-label public
/// suffixes, not the full Public Suffix List: a suffix it does not know (say `com.ar`) is taken
/// as one label, so `shop.com.ar` and `evil.com.ar` would both read as `com.ar`. That errs
/// strict for pinning (both collapse to one domain the user must have named, `com.ar`, which a
/// user rarely types), never toward accepting a lookalike under a known site.
public enum Domains {
    /// Multi-label public suffixes and shared hosting zones whose subdomains belong to
    /// different owners.
    public static let multiLabelSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "ltd.uk", "plc.uk",
        "com.au", "net.au", "org.au", "edu.au", "gov.au", "co.nz", "org.nz",
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp", "co.kr", "or.kr",
        "com.br", "com.mx", "com.ar", "com.co", "com.tr", "com.cn", "com.hk", "com.sg", "com.tw",
        "co.in", "net.in", "org.in", "co.za", "co.il", "com.pl", "co.id", "com.my",
        "github.io", "gitlab.io", "herokuapp.com", "blogspot.com", "netlify.app", "vercel.app",
        "pages.dev", "web.app", "firebaseapp.com", "azurewebsites.net", "cloudfront.net",
        "s3.amazonaws.com", "appspot.com",
        "sharepoint.com", "wordpress.com", "substack.com", "workers.dev", "ngrok-free.app", "ngrok.io", "ngrok.app",
        "notion.site", "blob.core.windows.net", "googleusercontent.com", "glitch.me", "repl.co", "replit.app",
        "onrender.com", "fly.dev", "surge.sh", "myshopify.com", "carrd.co", "tumblr.com", "wixsite.com",
        "weebly.com", "squarespace.com", "webflow.io", "framer.app", "deno.dev", "r2.dev", "cloudflare-ipfs.com",
        "translate.goog", "blogspot.co.uk", "neocities.org", "itch.io", "bitbucket.io",
    ]

    /// The registrable domain of a host or URL ("www.shop.amazon.co.uk" → "amazon.co.uk").
    public static func registrable(_ raw: String) -> String {
        var host = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: host), let h = url.host { host = h }
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count > 2, !labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return host }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        let lastThree = labels.suffix(3).joined(separator: ".")
        if multiLabelSuffixes.contains(lastThree) { return labels.suffix(min(4, labels.count)).joined(separator: ".") }
        if multiLabelSuffixes.contains(lastTwo) { return lastThree }
        return lastTwo
    }

    /// The owner's label of a registrable domain ("amazon.co.uk" → "amazon").
    public static func label(ofRegistrable domain: String) -> String {
        String(domain.split(separator: ".").first ?? "")
    }
}
