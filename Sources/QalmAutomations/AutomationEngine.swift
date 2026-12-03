import CoreGraphics
import Foundation
import Observation
import QalmCore

/// The Automations engine (spec 10B). Owns no sensors and no capabilities: triggers are
/// `passive` views of taxonomy leaves through `SensorHub`, and every action is a verb invoked
/// through the Core registry. It is event-driven: with every rule disabled or the engine paused
/// it holds no subscription and no timer.
@MainActor @Observable public final class AutomationEngine {
    /// `automations.paused`: the one global switch (10B.4 "Pause"). Menu, Island and pane write it.
    public static let pausedKey = SettingKey<Bool>("automations.paused", default: false)
    /// How long a rule's own actions mask edges on the leaves they change (10B.4 "Loop guard").
    static let guardSeconds: TimeInterval = 10
    static let maxChainDepth = 3
    static let globalMaxPerHour = 60
    static let confirmTimeout: TimeInterval = 300

    // MARK: Observable state (the pane reads these)

    public internal(set) var rules: [Rule] = []
    public internal(set) var runLog: [RunLogEntry] = []
    public private(set) var isRunning = false
    public private(set) var isPaused = false
    /// A storage or import problem to show in the pane.
    public internal(set) var lastError: String?
    /// Rules waiting for the user's Run or Skip.
    public private(set) var waitingRuleIDs: Set<String> = []

    // MARK: Dependencies

    @ObservationIgnored let context: AppContext
    @ObservationIgnored let store: RuleStore
    @ObservationIgnored let scheduler: any OneShotScheduling
    @ObservationIgnored let now: @MainActor () -> Date
    @ObservationIgnored let idleSeconds: @MainActor () -> TimeInterval?
    @ObservationIgnored let scripts: ScriptInspector

    // MARK: Runtime (all dropped by stop() and by pausing)

    @ObservationIgnored private var subscription: ObservationToken?
    @ObservationIgnored private var catalogToken: ObservationToken?
    @ObservationIgnored private var pauseToken: ObservationToken?
    @ObservationIgnored private var evaluators: [String: TriggerEvaluator] = [:]
    @ObservationIgnored private var values: LeafValues = [:]
    @ObservationIgnored private var readings: [MetricID: MetricReading] = [:]
    @ObservationIgnored private var timers: [String: ObservationToken] = [:]
    @ObservationIgnored private var debounces: [String: ObservationToken] = [:]
    @ObservationIgnored private var idleFired: Set<String> = []
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var waiters: [String: ConfirmWaiter] = [:]
    @ObservationIgnored private var running: Set<String> = []
    @ObservationIgnored private var windows: [String: GuardWindow] = [:]
    @ObservationIgnored var runStarts: [String: [Date]] = [:]
    @ObservationIgnored private var globalRuns: [Date] = []
    @ObservationIgnored var rateLimitedAt: [String: Date] = [:]
    @ObservationIgnored private(set) var generation = 0
    /// Script digests by file path, valid while the file's modification date and size hold, so a
    /// trust check (the editor's view body, every trigger) does not re-read and re-hash the file.
    @ObservationIgnored var digestCache: [String: CachedDigest] = [:]

    struct CachedDigest {
        var modified: Date
        var size: Int
        var digest: String
    }

    struct GuardWindow {
        var leaves: Set<MetricID>
        /// nil while the rule's actions are running.
        var until: Date?
        var chain: [String]
        func isActive(_ now: Date) -> Bool { until.map { $0 > now } ?? true }
    }

    /// `store` defaults to `automations.json` and `automation-log.json` in `context.settingsDirectory`.
    public init(context: AppContext, store: RuleStore? = nil,
                scheduler: any OneShotScheduling = RunLoopScheduler(),
                now: @escaping @MainActor () -> Date = { Date() },
                idleSeconds: @escaping @MainActor () -> TimeInterval? = { AutomationEngine.systemIdleSeconds() },
                scripts: ScriptInspector = .live) {
        self.context = context
        self.store = store ?? RuleStore(directory: context.settingsDirectory, log: context.log)
        self.scheduler = scheduler
        self.now = now
        self.idleSeconds = idleSeconds
        self.scripts = scripts
    }

    var sensors: any SensorHubProviding { context.sensors }

    /// Run tasks in flight (tests wait on this).
    var taskCount: Int { tasks.count }

    // MARK: Lifecycle

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        let loaded = store.loadRules()
        rules = loaded.rules
        lastError = loaded.error
        runLog = store.loadLog()
        for entry in runLog where Self.countsAsRun(entry.result) {
            runStarts[entry.ruleID, default: []].append(entry.date)
        }
        isPaused = context.settings.get(Self.pausedKey)
        withdrawInvalidTrust()
        pauseToken = context.settings.observe(Self.pausedKey) { [weak self] paused in
            self?.pausedChanged(paused)
        }
        reconcile()
        updatePausedBadge()
    }

    /// Halts everything: unsubscribes, cancels every timer, debounce, confirmation and running
    /// action, and ends the Island badge. Nothing fires afterwards.
    public func stop() {
        guard isRunning else { return }
        isRunning = false
        tearDownRuntime()
        pauseToken = nil
        catalogToken = nil
        context.activities.end(id: Self.pausedActivityID)
    }

    private func pausedChanged(_ paused: Bool) {
        guard isRunning, paused != isPaused else { return }
        isPaused = paused
        reconcile()
        updatePausedBadge()
    }

    /// Pauses or resumes (menu, Island, pane). Paused means unsubscribed: nothing is evaluated or
    /// queued, and resuming fires nothing retroactively.
    public func setPaused(_ paused: Bool) {
        context.settings.set(Self.pausedKey, paused)
        pausedChanged(paused)   // direct, in case the setting store reports no change
    }

    /// Drops every trigger-side resource: subscription, timers, debounces, edges and cached values.
    /// Runs in flight, confirmations and loop-guard windows stay.
    private func resetTriggers() {
        subscription?.cancel()
        subscription = nil
        timers.values.forEach { $0.cancel() }
        timers = [:]
        debounces.values.forEach { $0.cancel() }
        debounces = [:]
        evaluators = [:]
        idleFired = []
        values = [:]
        readings = [:]
    }

    /// Everything: also cancels running actions, pending confirmations and loop-guard windows.
    func tearDownRuntime() {
        generation += 1
        resetTriggers()
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
        for (ruleID, waiter) in waiters {
            context.notices.dismiss(id: Self.confirmNoticeID(ruleID))
            waiter.resolve(.cancelled)
        }
        waiters = [:]
        waitingRuleIDs = []
        running = []
        windows = [:]
    }

    /// Rebuilds subscriptions, evaluators and timers from the enabled rules, priming every edge
    /// from current values so nothing fires for a condition that is already true.
    func reconcile() {
        guard isRunning else { return }
        if catalogToken == nil {
            catalogToken = sensors.observeCatalog { [weak self] in self?.catalogChanged() }
        }
        guard !isPaused else {
            tearDownRuntime()
            return
        }
        resetTriggers()
        let active = rules.filter(\.enabled)
        guard !active.isEmpty else { return }
        var leaves = Set<MetricID>()
        for rule in active {
            guard let evaluator = TriggerEvaluator(trigger: rule.trigger) else { continue }
            evaluators[rule.id] = evaluator
            if evaluator.kind.mode != .clock && evaluator.kind.mode != .interval && evaluator.kind.mode != .idle {
                leaves.formUnion(evaluator.kind.leaves)
            }
        }
        for leaf in leaves {
            if let reading = sensors.latest(leaf) {
                readings[leaf] = reading
                values[leaf] = reading.value
            }
        }
        for rule in active {
            evaluators[rule.id]?.prime(values: values, readings: readings)
            armTimer(for: rule)
        }
        if !leaves.isEmpty {
            subscription = sensors.subscribe(leaves, demand: .passive) { [weak self] batch in
                self?.handle(batch)
            }
        }
    }

    private func catalogChanged() {
        guard isRunning, !isPaused else { return }
        reconcile()
    }

    // MARK: Readings and edges

    private func handle(_ batch: [MetricReading]) {
        guard isRunning, !isPaused else { return }
        for reading in batch {
            values[reading.id] = reading.value
            readings[reading.id] = reading
        }
        for rule in rules where rule.enabled {
            guard let evaluator = evaluators[rule.id] else { continue }
            for reading in batch where evaluator.kind.leaves.contains(reading.id) {
                if evaluator.kind.mode == .calendar {
                    armTimer(for: rule)
                    continue
                }
                switch evaluator.process(reading, values: values) {
                case .none: break
                case .fell: debounces.removeValue(forKey: rule.id)?.cancel()
                case .fire(let value): edge(rule, evaluator: evaluator, value: value)
                }
            }
        }
    }

    private func edge(_ rule: Rule, evaluator: TriggerEvaluator, value raw: String) {
        let value = evaluator.kind.mode == .predicate ? formatted(evaluator.kind.leaves.first, fallback: raw) : raw
        if let window = windows[rule.id], window.isActive(now()),
           !window.leaves.isDisjoint(with: Set(evaluator.kind.leaves)) {
            record(rule, trigger: value, result: .loopGuarded,
                   detail: "ignored: caused by this rule's own actions")
            return
        }
        let debounce = rule.limits.debounceSeconds
        guard evaluator.kind.mode == .predicate, debounce > 0 else {
            fire(rule.id, value: value)
            return
        }
        debounces.removeValue(forKey: rule.id)?.cancel()
        let ruleID = rule.id
        debounces[ruleID] = scheduler.schedule(after: debounce) { [weak self] in
            guard let self else { return }
            self.debounces.removeValue(forKey: ruleID)
            guard self.evaluators[ruleID]?.holds == true else { return }
            self.fire(ruleID, value: value)
        }
    }

    // MARK: Timers (time, idle, calendar rules only; none exist otherwise)

    private func armTimer(for rule: Rule) {
        timers.removeValue(forKey: rule.id)?.cancel()
        guard let kind = TriggerCatalog.kind(rule.trigger.type) else { return }
        let ruleID = rule.id
        switch kind.mode {
        case .clock:
            let days = Schedule.weekdays(from: rule.trigger.params["weekdays"]?.text ?? "")
            let time = rule.trigger.params["time"]?.text ?? "18:00"
            guard let next = Schedule.nextOccurrence(after: now(), time: time, days: days) else { return }
            timers[ruleID] = scheduler.schedule(after: next.timeIntervalSince(now())) { [weak self] in
                guard let self, self.isRunning, !self.isPaused else { return }
                self.fire(ruleID, value: time)
                if let current = self.rules.first(where: { $0.id == ruleID }), current.enabled { self.armTimer(for: current) }
            }
        case .interval:
            let hours = max(1, rule.trigger.params["hours"]?.number ?? 1)
            timers[ruleID] = scheduler.schedule(after: hours * 3600) { [weak self] in
                guard let self, self.isRunning, !self.isPaused else { return }
                self.fire(ruleID, value: "every \(Scalar.number(hours).text) h")
                if let current = self.rules.first(where: { $0.id == ruleID }), current.enabled { self.armTimer(for: current) }
            }
        case .idle:
            armIdleCheck(rule)
        case .calendar:
            armCalendar(rule, kind: kind)
        case .predicate, .appeared, .disappeared, .event:
            break
        }
    }

    /// "N minutes after the last input", re-armed when it fires early.
    private func armIdleCheck(_ rule: Rule) {
        let ruleID = rule.id
        let threshold = max(1, rule.trigger.params["minutes"]?.number ?? 30) * 60
        let idle = idleSeconds() ?? 0
        let delay: TimeInterval
        if idle >= threshold {
            // Already idle at arming time: prime without firing, check again after a full period.
            idleFired.insert(ruleID)
            delay = threshold
        } else {
            idleFired.remove(ruleID)
            delay = threshold - idle
        }
        timers[ruleID] = scheduler.schedule(after: delay) { [weak self] in
            guard let self, self.isRunning, !self.isPaused,
                  let current = self.rules.first(where: { $0.id == ruleID }), current.enabled else { return }
            let idleNow = self.idleSeconds() ?? 0
            if idleNow >= threshold {
                if self.idleFired.insert(ruleID).inserted {
                    self.fire(ruleID, value: "\(Int(threshold / 60)) min idle")
                }
                self.timers[ruleID] = self.scheduler.schedule(after: threshold) { [weak self] in
                    guard let self, let again = self.rules.first(where: { $0.id == ruleID }) else { return }
                    self.armIdleCheck(again)
                }
            } else {
                self.idleFired.remove(ruleID)
                self.armIdleCheck(current)
            }
        }
    }

    /// One one-shot to `start - minutesBefore` of the next event the leaf reports.
    private func armCalendar(_ rule: Rule, kind: TriggerKind) {
        let ruleID = rule.id
        guard let leaf = kind.leaves.first, let event = Self.parseEvent(values[leaf]),
              kind.filter?(rule.trigger, event.description) ?? true else { return }
        let before = (rule.trigger.params["minutesBefore"]?.number ?? 0) * 60
        let delay = event.start.timeIntervalSince(now()) - before
        guard delay >= 0 else { return }
        timers[ruleID] = scheduler.schedule(after: delay) { [weak self] in
            guard let self, self.isRunning, !self.isPaused else { return }
            self.timers.removeValue(forKey: ruleID)
            self.fire(ruleID, value: event.title)
        }
    }

    /// `system.calendar.nextEvent`: text `"<epoch seconds>\t<title>\t<calendar>"`, or a number
    /// (the start as epoch seconds).
    static func parseEvent(_ value: MetricValue?) -> (start: Date, title: String, description: String)? {
        switch value {
        case .number(let epoch): return (Date(timeIntervalSince1970: epoch), "", "")
        case .text(let text):
            let parts = text.components(separatedBy: "\t")
            guard let epoch = Double(parts[0]) else { return nil }
            let title = parts.count > 1 ? parts[1] : ""
            return (Date(timeIntervalSince1970: epoch), title, text)
        default: return nil
        }
    }

    // MARK: Firing pipeline

    /// A trigger fired (after debounce). Applies loop guard, conditions, limits and trust, then
    /// confirmation and the run itself.
    func fire(_ ruleID: String, value: String) {
        guard isRunning, !isPaused, let rule = rules.first(where: { $0.id == ruleID }), rule.enabled,
              let evaluator = evaluators[ruleID] else { return }
        let date = now()
        let leaves = Set(evaluator.kind.leaves)

        // Loop guard and chain depth.
        if let own = windows[ruleID], own.isActive(date), !own.leaves.isDisjoint(with: leaves) {
            record(rule, trigger: value, result: .loopGuarded, detail: "ignored: caused by this rule's own actions")
            return
        }
        var chain = [ruleID]
        let parent = windows.filter { $0.key != ruleID && $0.value.isActive(date) && !$0.value.leaves.isDisjoint(with: leaves) }
            .max { ($0.value.until ?? .distantFuture) < ($1.value.until ?? .distantFuture) }
        if let parent {
            chain = parent.value.chain + [ruleID]
            if parent.value.chain.contains(ruleID) {
                record(rule, trigger: value, result: .loopGuarded, detail: "chain cut: returns to a rule already in it")
                return
            }
            if chain.count > Self.maxChainDepth {
                record(rule, trigger: value, result: .loopGuarded, detail: "chain cut: deeper than \(Self.maxChainDepth)")
                return
            }
        }

        // Conditions: all must hold.
        let env = conditionEnvironment(for: rule)
        guard rule.conditions.allSatisfy({ ConditionEvaluator.evaluate($0, in: env).holds }) else { return }

        // Limits: cooldown, per rule per hour, all rules per hour.
        if let reason = limitReason(for: rule, at: date) {
            rateLimitedAt[ruleID] = date
            record(rule, trigger: value, result: .rateLimited, detail: reason)
            return
        }

        // Trust.
        if requiresTrust(rule), rule.confirm == .none {
            switch trustVerdict(rule) {
            case .trusted: break
            case .unverifiable:
                record(rule, trigger: value, result: .skipped,
                       detail: "cannot run now: its script cannot be found (the Launcher may be off); trust is kept")
                return
            case .untrusted:
                record(rule, trigger: value, result: .skipped, detail: "trust withdrawn: the rule or its script changed")
                disable(ruleID)
                return
            }
        }
        if running.contains(ruleID) || waiters[ruleID] != nil {
            record(rule, trigger: value, result: .skipped, detail: "already running or waiting for an answer")
            return
        }

        // Reserve the slot now, so a burst of edges cannot overrun the limits before the first run starts.
        runStarts[ruleID, default: []].append(date)
        globalRuns.append(date)
        rateLimitedAt.removeValue(forKey: ruleID)

        let token = UUID()
        let generation = generation
        tasks[token] = Task { [weak self] in
            guard let self else { return }
            defer { self.tasks.removeValue(forKey: token) }
            if rule.confirm == .askEveryTime {
                switch await self.askUser(rule, value: value) {
                case .run: break
                case .skip:
                    self.releaseSlot(ruleID, date)
                    self.record(rule, trigger: value, result: .declined, detail: "skipped by the user")
                    return
                case .expired:
                    self.releaseSlot(ruleID, date)
                    self.record(rule, trigger: value, result: .expired, detail: "no answer within 5 minutes")
                    return
                case .cancelled:
                    self.releaseSlot(ruleID, date)
                    return
                }
            }
            guard self.generation == generation, self.isRunning, !self.isPaused else { return }
            await self.execute(rule, trigger: value, chain: chain)
        }
    }

    private func releaseSlot(_ ruleID: String, _ date: Date) {
        if let index = runStarts[ruleID]?.lastIndex(of: date) { runStarts[ruleID]?.remove(at: index) }
        if let index = globalRuns.lastIndex(of: date) { globalRuns.remove(at: index) }
    }

    private func limitReason(for rule: Rule, at date: Date) -> String? {
        let hourAgo = date.addingTimeInterval(-3600)
        let own = (runStarts[rule.id] ?? []).filter { $0 > hourAgo }
        runStarts[rule.id] = own
        globalRuns.removeAll { $0 <= hourAgo }
        if let last = own.last, date.timeIntervalSince(last) < rule.limits.cooldownSeconds {
            return "cooldown: \(Int(rule.limits.cooldownSeconds)) s between runs"
        }
        if own.count >= rule.limits.maxPerHour { return "limit: \(rule.limits.maxPerHour) runs an hour for this rule" }
        if globalRuns.count >= Self.globalMaxPerHour { return "limit: \(Self.globalMaxPerHour) runs an hour across all rules" }
        return nil
    }

    func conditionEnvironment(for rule: Rule) -> ConditionEnvironment {
        ConditionEnvironment(value: { [weak self] leaf in self?.value(of: leaf) }, now: now(),
                             lastRun: runStarts[rule.id]?.max())
    }

    /// The current value of a leaf: what the hub last published, not a new read.
    func value(of leaf: MetricID) -> MetricValue? {
        values[leaf] ?? sensors.latest(leaf)?.value
    }

    // MARK: Running actions

    /// Runs the actions in order through the verb registry. `chain` is the loop-guard chain.
    func execute(_ rule: Rule, trigger: String, chain: [String], manual: Bool = false) async {
        let ruleID = rule.id
        let started = now()
        var affected = Set<MetricID>()
        for action in rule.actions { affected.formUnion(verb(for: action.verb)?.affects ?? []) }
        windows[ruleID] = GuardWindow(leaves: affected, until: nil, chain: chain)
        running.insert(ruleID)
        let generation = generation
        let resolver = templateResolver(trigger: trigger)
        var entries: [ActionLogEntry] = []
        var stopped = false
        for action in rule.actions {
            if stopped || Task.isCancelled || self.generation != generation {
                entries.append(ActionLogEntry(verb: action.verb, outcome: .skipped))
                continue
            }
            let params = resolver.resolve(action.params)
            let (outcome, detail) = await perform(action.verb, params: params, ruleID: ruleID)
            entries.append(ActionLogEntry(verb: action.verb, outcome: outcome, detail: detail))
            if outcome != .ran && !action.continueOnError { stopped = true }
        }
        running.remove(ruleID)
        if self.generation != generation { return }   // stopped or paused meanwhile: nothing more to say
        windows[ruleID]?.until = now().addingTimeInterval(Self.guardSeconds)
        let result = entries.first(where: { $0.outcome != .ran })?.outcome ?? .ran
        append(RunLogEntry(date: started, ruleID: ruleID, ruleName: rule.name, trigger: manual ? "manual" : trigger,
                           result: result, actions: entries))
    }

    private func perform(_ verbID: String, params: [String: VerbValue], ruleID: String) async -> (ActionOutcomeKind, String?) {
        guard let verb = verb(for: verbID) else { return (.failed, "feature is off") }
        let problems = verb.validate(params)
        guard problems.isEmpty else { return (.failed, problems.joined(separator: "; ")) }
        switch await verb.run(params, VerbContext(initiator: .automation(ruleID: ruleID))) {
        case .done(let text): return (.ran, text)
        case .failed(let reason): return (.failed, reason)
        case .declined: return (.declined, nil)
        }
    }

    /// The registry's verb. An action whose feature is off has none and fails visibly.
    func verb(for id: String) -> Verb? { context.verbs.verb(id) }

    func templateResolver(trigger: String) -> TemplateResolver {
        TemplateResolver(triggerValue: trigger, leafText: { [weak self] leaf in self?.leafText(leaf) }, now: now())
    }

    /// A leaf's current value formatted with its unit. `cpu.top.name` is the first process of `cpu.top`.
    func leafText(_ leaf: MetricID) -> String? {
        if leaf.rawValue == "cpu.top.name" {
            guard let first = LeafValue.items(value(of: "cpu.top"))?.first else { return nil }
            return first.components(separatedBy: CharacterSet(charactersIn: "\t|")).first?.trimmingCharacters(in: .whitespaces)
        }
        guard let value = value(of: leaf) else { return nil }
        if let descriptor = sensors.descriptor(leaf) { return HUDFormat.reading(value, descriptor: descriptor) }
        return LeafValue.text(value)
    }

    func formatted(_ leaf: MetricID?, fallback: String) -> String {
        guard let leaf else { return fallback }
        return leafText(leaf) ?? fallback
    }

    // MARK: Asking the user

    enum Answer { case run, skip, expired, cancelled }

    @MainActor final class ConfirmWaiter {
        private var continuation: CheckedContinuation<Answer, Never>?
        private var early: Answer?
        var expiry: ObservationToken?

        func wait() async -> Answer {
            if let early { return early }
            return await withCheckedContinuation { continuation = $0 }
        }

        func resolve(_ answer: Answer) {
            expiry?.cancel()
            expiry = nil
            if let continuation {
                self.continuation = nil
                continuation.resume(returning: answer)
            } else if early == nil {
                early = answer
            }
        }
    }

    static func confirmNoticeID(_ ruleID: String) -> String { "automation.confirm.\(ruleID)" }

    /// "Ask every time": an `automation.confirm` notice with Run and Skip. Unanswered for 5
    /// minutes it expires and nothing runs. While the screen is locked it simply keeps waiting.
    private func askUser(_ rule: Rule, value: String) async -> Answer {
        let waiter = ConfirmWaiter()
        let ruleID = rule.id
        waiters[ruleID] = waiter
        waitingRuleIDs.insert(ruleID)
        let noticeID = Self.confirmNoticeID(ruleID)
        let summary = rule.actions.map { action -> String in
            verb(for: action.verb)?.title ?? action.verb
        }.joined(separator: ", ")
        context.notices.show(Notice(
            id: noticeID, title: "Run \"\(rule.name)\"?",
            message: "\(TriggerCatalog.kind(rule.trigger.type)?.words(for: rule.trigger) ?? rule.trigger.type): \(summary)",
            symbol: "arrow.triangle.branch", urgency: .normal,
            actions: [Notice.Action(id: "run", title: "Run", role: .primary) { waiter.resolve(.run) },
                      Notice.Action(id: "skip", title: "Skip", role: .cancel) { waiter.resolve(.skip) }]))
        waiter.expiry = scheduler.schedule(after: Self.confirmTimeout) { [weak self] in
            self?.context.notices.dismiss(id: noticeID)
            waiter.resolve(.expired)
        }
        let answer = await waiter.wait()
        if waiters[ruleID] === waiter { waiters.removeValue(forKey: ruleID) }
        waitingRuleIDs.remove(ruleID)
        return answer
    }

    // MARK: Log

    static func countsAsRun(_ result: ActionOutcomeKind) -> Bool {
        switch result {
        case .ran, .failed, .declined: true
        case .skipped, .expired, .rateLimited, .loopGuarded: false
        }
    }

    /// A run that never started (dropped, guarded, expired): one entry, every action marked the same.
    func record(_ rule: Rule, trigger: String, result: ActionOutcomeKind, detail: String) {
        append(RunLogEntry(date: now(), ruleID: rule.id, ruleName: rule.name, trigger: trigger, result: result,
                           actions: rule.actions.enumerated().map { index, action in
                               ActionLogEntry(verb: action.verb, outcome: result, detail: index == 0 ? detail : nil)
                           }))
    }

    func append(_ entry: RunLogEntry) {
        runLog.append(entry)
        if runLog.count > RunLogEntry.capacity { runLog.removeFirst(runLog.count - RunLogEntry.capacity) }
        if let error = store.saveLog(runLog) { lastError = error }
    }

    // MARK: Island badge

    static let pausedActivityID = "automation.paused"

    private func updatePausedBadge() {
        guard isRunning, isPaused else {
            context.activities.end(id: Self.pausedActivityID)
            return
        }
        context.activities.post(Activity(
            id: Self.pausedActivityID, kind: .automation, lifetime: .ongoing,
            glyph: ActivityGlyph(symbol: "pause.circle", tint: .caution), readout: .text("PAUSED"),
            title: "RULES PAUSED", subtitle: "No automation runs until you resume.",
            actions: [ActivityAction(id: "resume", title: "Resume", symbol: "play.fill") { [weak self] in
                self?.setPaused(false)
            }]))
    }

    // MARK: System idle

    /// Seconds since the last user input: a read of the session's event source, taken only when
    /// an idle rule's one-shot timer fires. Nothing is monitored.
    public static func systemIdleSeconds() -> TimeInterval? {
        guard let anyEvent = CGEventType(rawValue: ~0) else { return nil }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyEvent)
    }
}
