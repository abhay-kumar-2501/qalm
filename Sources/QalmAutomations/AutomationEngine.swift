import AppKit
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
    /// A clock, interval or calendar run that comes due this late (the Mac slept, the clock
    /// changed) is skipped, not run at a surprising time.
    static let staleLimit: TimeInterval = 120
    /// The log line for a timed run skipped because it came due too late.
    static let missedDetail = "Missed: the Mac was asleep or the clock changed"
    /// When each "every N hours" rule last came due, in seconds since 1970 by rule ID, so its
    /// next run keeps its rhythm across edits to other rules, relaunches and sleep.
    static let intervalAnchorsKey = SettingKey<[String: Double]>("automations.intervalAnchors", default: [:])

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
    /// The calendar clock rules, time conditions and `{date}`/`{time}` use. It follows the
    /// Mac's time zone (`Calendar.autoupdatingCurrent`) unless a test pins one.
    @ObservationIgnored let calendar: @MainActor () -> Calendar
    /// Calls back when wall-clock time may have jumped: wake, unlock, a clock or time zone change.
    @ObservationIgnored let observeTimeJumps: @MainActor (@escaping @MainActor () -> Void) -> ObservationToken

    // MARK: Runtime (all dropped by stop() and by pausing)

    @ObservationIgnored private var subscription: ObservationToken?
    @ObservationIgnored private var catalogToken: ObservationToken?
    @ObservationIgnored private var pauseToken: ObservationToken?
    @ObservationIgnored private var evaluators: [String: TriggerEvaluator] = [:]
    @ObservationIgnored private var values: LeafValues = [:]
    @ObservationIgnored private var readings: [MetricID: MetricReading] = [:]
    @ObservationIgnored private var timers: [String: ObservationToken] = [:]
    /// The armed due date of each clock, interval and calendar rule (the one-shot in `timers`).
    @ObservationIgnored private var slots: [String: TimedSlot] = [:]
    /// Held only while a clock, interval or calendar rule is armed.
    @ObservationIgnored private var timeJumpToken: ObservationToken?
    @ObservationIgnored private var intervalAnchors: [String: Double] = [:]
    /// The start of the event each calendar rule last reminded about (run or missed), so a
    /// re-arm before the event starts does not remind twice.
    @ObservationIgnored private var calendarHandled: [String: Date] = [:]
    /// The rules file could not be loaded this session: its rules (and their rhythm) may come back.
    @ObservationIgnored private var rulesLoadFailed = false
    /// Collapsed log entries not yet written (see `append`).
    @ObservationIgnored private var logDirty = false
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

    struct TimedSlot {
        var due: Date
        var value: String
        /// A late run is still worth it until this moment: a calendar reminder until the event
        /// starts. Nil means `due + staleLimit` (clock and interval rules).
        var runUntil: Date?
        /// The event a calendar reminder is about.
        var eventStart: Date?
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
                scripts: ScriptInspector = .live,
                calendar: @escaping @MainActor () -> Calendar = { .autoupdatingCurrent },
                observeTimeJumps: @escaping @MainActor (@escaping @MainActor () -> Void) -> ObservationToken
                    = { AutomationEngine.observeSystemTimeJumps($0) }) {
        self.context = context
        self.store = store ?? RuleStore(directory: context.settingsDirectory, log: context.log)
        self.scheduler = scheduler
        self.now = now
        self.idleSeconds = idleSeconds
        self.scripts = scripts
        self.calendar = calendar
        self.observeTimeJumps = observeTimeJumps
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
        rulesLoadFailed = loaded.error != nil
        runLog = store.loadLog()
        for entry in runLog where Self.countsAsRun(entry.result) {
            runStarts[entry.ruleID, default: []].append(entry.date)
        }
        isPaused = context.settings.get(Self.pausedKey)
        intervalAnchors = context.settings.get(Self.intervalAnchorsKey)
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
        flushLog()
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
        slots = [:]
        timeJumpToken?.cancel()
        timeJumpToken = nil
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
        // A one-shot that is already due (its run-loop timer has not fired yet) runs after the
        // re-arm below instead of being pushed to its next occurrence.
        let date = now()
        let overdue = slots.filter { $0.value.due <= date }
        resetTriggers()
        let active = rules.filter(\.enabled)
        if !rulesLoadFailed { pruneIntervalAnchors(keeping: active) }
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
        if active.contains(where: { rule in evaluators[rule.id].map { Self.isTimed($0.kind.mode) } ?? false }) {
            timeJumpToken = observeTimeJumps { [weak self] in self?.timeMayHaveJumped() }
        }
        if !leaves.isEmpty {
            subscription = sensors.subscribe(leaves, demand: .passive) { [weak self] batch in
                self?.handle(batch)
            }
        }
        for (id, slot) in overdue {
            guard rule(id)?.enabled == true, let mode = evaluators[id]?.kind.mode, Self.isTimed(mode) else { continue }
            timers.removeValue(forKey: id)?.cancel()
            slots[id] = slot
            slotDue(id)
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

    /// `notBefore`: a clock rule that just came due is armed from at least its due time, so a
    /// clock moved back a moment (NTP) cannot bring today's run around again.
    private func armTimer(for rule: Rule, notBefore: Date? = nil) {
        timers.removeValue(forKey: rule.id)?.cancel()
        slots.removeValue(forKey: rule.id)
        guard let kind = TriggerCatalog.kind(rule.trigger.type) else { return }
        let ruleID = rule.id
        switch kind.mode {
        case .clock:
            let days = Schedule.weekdays(from: rule.trigger.params["weekdays"]?.text ?? "")
            let time = rule.trigger.params["time"]?.text ?? "18:00"
            let after = max(now(), notBefore ?? .distantPast)
            guard let next = Schedule.nextOccurrence(after: after, time: time, days: days, calendar: calendar()) else { return }
            armSlot(ruleID, due: next, value: time)
        case .interval:
            let hours = max(1, rule.trigger.params["hours"]?.number ?? 1)
            armSlot(ruleID, due: nextIntervalDue(ruleID, period: hours * 3600), value: "every \(Scalar.number(hours).text) h")
        case .idle:
            armIdleCheck(rule)
        case .calendar:
            armCalendar(rule, kind: kind)
        case .predicate, .appeared, .disappeared, .event:
            break
        }
    }

    static func isTimed(_ mode: TriggerKind.Mode) -> Bool {
        mode == .clock || mode == .interval || mode == .calendar
    }

    /// One precise one-shot to `due`: the user expects "at 18:00" at 18:00, not minutes later.
    private func armSlot(_ ruleID: String, due: Date, value: String, eventStart: Date? = nil) {
        slots[ruleID] = TimedSlot(due: due, value: value, runUntil: eventStart, eventStart: eventStart)
        timers[ruleID] = scheduler.schedule(after: max(0, due.timeIntervalSince(now())), tolerance: .precise) { [weak self] in
            self?.slotDue(ruleID)
        }
    }

    /// A clock, interval or calendar one-shot came due, or a wake found it overdue. Runs the rule
    /// unless it is too late (more than `staleLimit` for clock and interval rules, after the event
    /// started for a calendar reminder), which is logged as missed. Then arms the next clock or
    /// interval run.
    private func slotDue(_ ruleID: String) {
        guard isRunning, !isPaused, let slot = slots.removeValue(forKey: ruleID) else { return }
        timers.removeValue(forKey: ruleID)?.cancel()
        guard let mode = evaluators[ruleID]?.kind.mode, let current = rule(ruleID), current.enabled else { return }
        if mode == .interval { setIntervalAnchor(ruleID, slot.due) }
        if let start = slot.eventStart { calendarHandled[ruleID] = start }
        if now() <= slot.runUntil ?? slot.due.addingTimeInterval(Self.staleLimit) {
            fire(ruleID, value: slot.value)
        } else {
            record(current, trigger: slot.value, result: .skipped, detail: Self.missedDetail)
        }
        if mode == .clock || mode == .interval, let again = rule(ruleID), again.enabled {
            armTimer(for: again, notBefore: slot.due)
        }
    }

    /// Wake, unlock, a clock or time zone change: a run-loop timer stalls during sleep and its
    /// date was worked out with the old clock. Overdue runs fire (or are skipped when stale), and
    /// every other clock, interval and calendar rule is armed again from the wall clock now.
    func timeMayHaveJumped() {
        guard isRunning, !isPaused else { return }
        let date = now()
        for id in rules.filter(\.enabled).map(\.id) {
            guard let rule = self.rule(id), rule.enabled, let mode = evaluators[id]?.kind.mode, Self.isTimed(mode) else { continue }
            if let slot = slots[id], slot.due <= date { slotDue(id) } else { armTimer(for: rule) }
        }
    }

    /// When an armed clock, interval or calendar rule runs next (tests, Diagnostics).
    func nextDue(of ruleID: String) -> Date? { slots[ruleID]?.due }

    /// The next run of an "every N hours" rule: one period after it last came due. A rule seen
    /// for the first time starts now. Runs that passed while paused, asleep or quit are skipped,
    /// keeping the rhythm (a wake that finds one just due runs it through `slotDue` instead).
    private func nextIntervalDue(_ ruleID: String, period: TimeInterval) -> Date {
        let date = now()
        guard let saved = intervalAnchors[ruleID] else {
            setIntervalAnchor(ruleID, date)
            return date.addingTimeInterval(period)
        }
        var anchor = Date(timeIntervalSince1970: saved)
        if anchor > date {
            anchor = date   // the clock moved back: start over from now
        } else if anchor.addingTimeInterval(period) <= date {
            anchor = anchor.addingTimeInterval((date.timeIntervalSince(anchor) / period).rounded(.down) * period)
        }
        if anchor.timeIntervalSince1970 != saved { setIntervalAnchor(ruleID, anchor) }
        return anchor.addingTimeInterval(period)
    }

    private func setIntervalAnchor(_ ruleID: String, _ date: Date) {
        intervalAnchors[ruleID] = date.timeIntervalSince1970
        context.settings.set(Self.intervalAnchorsKey, intervalAnchors)
    }

    /// Forgets the rhythm of rules that are gone, switched off or no longer "every N hours", so
    /// switching one on again starts from then.
    private func pruneIntervalAnchors(keeping active: [Rule]) {
        let keep = Set(active.filter { TriggerCatalog.kind($0.trigger.type)?.mode == .interval }.map(\.id))
        let kept = intervalAnchors.filter { keep.contains($0.key) }
        guard kept.count != intervalAnchors.count else { return }
        intervalAnchors = kept
        context.settings.set(Self.intervalAnchorsKey, kept)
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
        // Until the event starts a reminder is still useful, even if its moment passed (asleep).
        guard event.start > now(), calendarHandled[ruleID] != event.start else { return }
        armSlot(ruleID, due: event.start.addingTimeInterval(-before), value: event.title, eventStart: event.start)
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
                             lastRun: runStarts[rule.id]?.max(), calendar: calendar())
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
        TemplateResolver(triggerValue: trigger, leafText: { [weak self] leaf in self?.leafText(leaf) }, now: now(),
                         calendar: calendar())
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
        if waiters[ruleID] === waiter {
            waiters.removeValue(forKey: ruleID)
            waitingRuleIDs.remove(ruleID)
        }
        return answer
    }

    /// Withdraws the rule's open "Run?" question (the rule was deleted, switched off or edited):
    /// nothing runs from it, whatever the user clicks later.
    func cancelPendingConfirmation(_ ruleID: String) {
        guard let waiter = waiters.removeValue(forKey: ruleID) else { return }
        waitingRuleIDs.remove(ruleID)
        context.notices.dismiss(id: Self.confirmNoticeID(ruleID))
        waiter.resolve(.cancelled)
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

    /// Adds a log entry. A rate-limited or loop-guarded entry that repeats the previous one (a
    /// burst of edges) replaces it instead of adding a line, and is written
    /// with the next new entry or at stop rather than rewriting the file every time.
    func append(_ entry: RunLogEntry) {
        if let last = runLog.last, Self.collapses(entry, onto: last) {
            runLog[runLog.count - 1] = entry
            logDirty = true
            return
        }
        runLog.append(entry)
        if runLog.count > RunLogEntry.capacity { runLog.removeFirst(runLog.count - RunLogEntry.capacity) }
        saveLog()
    }

    static func collapses(_ entry: RunLogEntry, onto last: RunLogEntry) -> Bool {
        (entry.result == .rateLimited || entry.result == .loopGuarded)
            && entry.ruleID == last.ruleID && entry.result == last.result
            && entry.actions.first?.detail == last.actions.first?.detail
    }

    private func saveLog() {
        logDirty = false
        if let error = store.saveLog(runLog) { lastError = error }
    }

    private func flushLog() {
        if logDirty { saveLog() }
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

    // MARK: Time jumps

    /// Wake from sleep, screen wake, unlock, returning to the session, and clock or time zone
    /// changes: notification-driven, nothing polls.
    public static func observeSystemTimeJumps(_ onJump: @escaping @MainActor () -> Void) -> ObservationToken {
        let local = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed: NotificationCenter = DistributedNotificationCenter.default()
        let sources: [(NotificationCenter, Notification.Name)] = [
            (local, .NSSystemClockDidChange), (local, .NSSystemTimeZoneDidChange),
            (workspace, NSWorkspace.didWakeNotification), (workspace, NSWorkspace.screensDidWakeNotification),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification),
            (distributed, Notification.Name("com.apple.screenIsUnlocked")),
        ]
        let registrations: [(NotificationCenter, any NSObjectProtocol)] = sources.map { center, name in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { onJump() }
            })
        }
        nonisolated(unsafe) let unsafeRegistrations = registrations
        return ObservationToken {
            for (center, token) in unsafeRegistrations { center.removeObserver(token) }
        }
    }

    // MARK: System idle

    /// Seconds since the last user input: a read of the session's event source, taken only when
    /// an idle rule's one-shot timer fires. Nothing is monitored.
    public static func systemIdleSeconds() -> TimeInterval? {
        guard let anyEvent = CGEventType(rawValue: ~0) else { return nil }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyEvent)
    }
}
