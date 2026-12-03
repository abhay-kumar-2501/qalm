import Foundation
import QalmCore
import Testing
@testable import QalmAutopilot

private typealias F = GrantFixtures

/// Validation: what can never be stored (PRD 8.2, 8.3).
@Suite struct GrantValidationTests {
    static let valid: [AutonomyGrant] = [
        F.grant(.writeOverwrite, .folder(F.desktop)), F.grant(.writeOverwrite, .app("com.apple.Notes")),
        F.trashGrant(), F.grant(.deleteTrash, .app("com.apple.finder")),
        F.grant(.sendEmail, .app("com.apple.mail")), F.grant(.sendMessage, .app("com.apple.MobileSMS")),
        F.grant(.calendarInvite, .app("com.apple.iCal")), F.grant(.clipboardWrite, .app("com.apple.Notes")),
        F.grant(.submitForm, .site("example.com")), F.grant(.submitForm, .app("com.apple.Safari")),
        F.grant(.postPublic, .site("example.com")), F.grant(.shareFile, .site("example.com")),
        F.grant(.networkFetch, .site("example.com")), F.grant(.settingsApp, .app("com.apple.Notes")),
        F.grant(.runShortcut, .shortcut("Log Water")), F.grant(.mcpCall, .mcpTool(server: "notes", tool: "add")),
    ]

    @Test(arguments: GrantValidationTests.valid)
    func everyGrantableClassWithItsTargetIsValid(grant: AutonomyGrant) {
        #expect(GrantStore.validate(grant) == nil)
    }

    @Test(arguments: [ActionClass.purchaseCommit, .secretEntry, .scheduleCreate, .memoryWrite, .destructiveOther, .outwardOther,
                      "mystery.class", ""])
    func aNeverGrantableClassIsRefused(cls: ActionClass) {
        for target in [AutonomyGrant.Target.app("com.apple.mail"), .site("example.com"), .folder(F.desktop), .shortcut("x")] {
            let why = GrantStore.validate(F.grant(cls, target))
            #expect(why?.contains("can never run under a grant") == true, "\(cls) \(target)")
        }
    }

    @Test(arguments: [ActionClass.readLocal, .readWeb, .writeLocal])
    func aClassThatNeedsNoGrantIsRefused(cls: ActionClass) {
        #expect(GrantStore.validate(F.grant(cls, .folder(F.desktop)))?.contains("needs no grant") == true)
    }

    @Test(arguments: [
        (ActionClass.sendEmail, AutonomyGrant.Target.folder(GrantFixtures.desktop)),
        (.sendEmail, .site("example.com")),
        (.deleteTrash, .site("example.com")),
        (.deleteTrash, .shortcut("x")),
        (.runShortcut, .app("com.apple.Notes")),
        (.runShortcut, .folder(GrantFixtures.desktop)),
        (.mcpCall, .shortcut("x")),
        (.mcpCall, .app("com.apple.Notes")),
        (.shareFile, .app("com.apple.Notes")),
        (.shareFile, .folder(GrantFixtures.desktop)),
        (.networkFetch, .app("com.apple.Notes")),
        (.settingsApp, .site("example.com")),
        (.submitForm, .folder(GrantFixtures.desktop)),
    ])
    func aTargetOfTheWrongKindIsRefused(cls: ActionClass, target: AutonomyGrant.Target) {
        let why = GrantStore.validate(F.grant(cls, target))
        #expect(why?.contains("attaches to") == true)
    }

    @Test(arguments: [AutopilotAppAccessDefaults.ownBundleID, "com.apple.systempreferences", "com.apple.Passwords",
                      "com.1password.1password", "com.apple.keychainaccess"])
    func aDeniedOrOwnAppIsNeverATarget(app: String) {
        for cls in [ActionClass.sendEmail, .settingsApp, .deleteTrash, .writeOverwrite] {
            #expect(GrantStore.validate(F.grant(cls, .app(app))) != nil, "\(cls) on \(app)")
        }
    }

    @Test func qalmItselfGetsItsOwnMessage() {
        #expect(GrantStore.validate(F.grant(.sendEmail, .app(AutopilotAppAccessDefaults.ownBundleID)))?.contains("qalm itself") == true)
    }

    @Test func aDeniedAppNamesWhyItIsDenied() {
        #expect(GrantStore.validate(F.grant(.settingsApp, .app("com.apple.systempreferences")))?.contains("System Settings") == true)
        #expect(GrantStore.validate(F.grant(.sendEmail, .app("com.apple.Passwords")))?.contains("password manager") == true)
    }

    @Test(arguments: [
        AutonomyGrant.Target.app(""), .site(""), .site("  "), .site("example.com/path"), .folder(URL(fileURLWithPath: "/")),
        .folder(URL(string: "https://example.com/")!), .shortcut(""), .shortcut("   "), .mcpTool(server: "", tool: "x"),
        .mcpTool(server: "x", tool: ""),
    ])
    func aTargetThatNamesNothingIsRefused(target: AutonomyGrant.Target) {
        let cls: ActionClass = switch target.kind {
        case .app: .sendEmail
        case .site: .submitForm
        case .folder: .deleteTrash
        case .shortcut: .runShortcut
        case .mcpTool: .mcpCall
        }
        #expect(GrantStore.validate(F.grant(cls, target)) != nil)
    }

    @Test(arguments: [
        AutonomyGrant.Constraints(maxPerDay: 0), .init(maxPerDay: -1), .init(maxPerRun: 0), .init(olderThanDays: -1),
        .init(recipientRule: "addresses"), .init(recipientRule: "addresses", recipients: []),
        .init(recipientRule: "domains"), .init(recipientRule: "domains", recipientDomains: []),
        .init(recipientRule: "everyone"),
    ])
    func aBadConstraintIsRefused(constraints: AutonomyGrant.Constraints) {
        #expect(GrantStore.validate(F.grant(.sendEmail, .app("com.apple.mail"), constraints)) != nil)
    }

    @Test(arguments: [
        AutonomyGrant.Constraints(maxPerDay: 1), .init(maxPerRun: 1), .init(olderThanDays: 0), .init(recipientRule: "contacts"),
        .init(recipientRule: "replyToSender"), .init(recipientRule: "addresses", recipients: ["a@b.co"]),
        .init(recipientRule: "domains", recipientDomains: ["b.co"]), .init(fileFilter: "pdf"), .init(attachments: ["a.pdf"]),
    ])
    func aGoodConstraintIsAccepted(constraints: AutonomyGrant.Constraints) {
        #expect(GrantStore.validate(F.grant(.sendEmail, .app("com.apple.mail"), constraints)) == nil)
    }
}

/// The store: save, replace, revoke, expire, uses and the `qalm.grants/1` file.
@MainActor @Suite struct GrantStoreTests {
    let dir = TempDir()
    var fileURL: URL { dir.url.appendingPathComponent("Autopilot/grants.json") }

    final class Clock: @unchecked Sendable {
        var date = F.now
        func read() -> Date { date }
    }

    func store(_ clock: Clock = Clock(), file: Bool = true) -> GrantStore {
        let read: @Sendable () -> Date = { clock.read() }
        return GrantStore(fileURL: file ? fileURL : nil, now: read)
    }

    // save

    @Test func aValidGrantIsSavedNewestFirst() {
        let s = store(file: false)
        #expect(s.save(F.trashGrant(id: "a")) == nil)
        #expect(s.save(F.trashGrant(id: "b")) == nil)
        #expect(s.grants.map(\.id) == ["b", "a"])
        #expect(s.grant(id: "a")?.id == "a")
        #expect(s.grant(id: "zzz") == nil)
    }

    @Test(arguments: [ActionClass.purchaseCommit, .secretEntry, .scheduleCreate, .memoryWrite, "mystery.class", .readLocal, .writeLocal])
    func aRefusedSaveStoresNothingAndWritesNoFile(cls: ActionClass) {
        let s = store()
        #expect(s.save(F.grant(cls, .folder(F.desktop))) != nil)
        #expect(s.grants.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test func aTargetOfTheWrongKindOrADeniedAppStoresNothing() {
        let s = store()
        #expect(s.save(F.grant(.deleteTrash, .site("example.com"))) != nil)
        #expect(s.save(F.grant(.settingsApp, .app("com.apple.systempreferences"))) != nil)
        #expect(s.save(F.grant(.sendEmail, .app(AutopilotAppAccessDefaults.ownBundleID))) != nil)
        #expect(s.save(F.grant(.sendEmail, .app("com.apple.Passwords"))) != nil)
        #expect(s.grants.isEmpty)
    }

    @Test func saveOfTheSameIDReplacesButKeepsTheUses() {
        let s = store(file: false)
        s.save(F.trashGrant())
        s.recordUse(id: "g1", at: F.now)
        s.recordUse(id: "g1", at: F.now.addingTimeInterval(5))
        var edited = F.trashGrant(.init(fileFilter: "png"))
        edited.createdAt = F.now.addingTimeInterval(9999)
        #expect(s.save(edited) == nil)
        #expect(s.grants.count == 1)
        #expect(s.grants[0].uses == 2)
        #expect(s.grants[0].lastUsedAt == F.now.addingTimeInterval(5))
        #expect(s.grants[0].createdAt == F.now)
        #expect(s.grants[0].constraints.fileFilter == "png")
    }

    @Test func aRefusedReplacementKeepsTheOldGrant() {
        let s = store(file: false)
        s.save(F.trashGrant())
        #expect(s.save(F.trashGrant(.init(maxPerDay: 0))) != nil)
        #expect(s.grants[0].constraints.maxPerDay == nil)
    }

    @Test func revokeRemovesTheGrantAndItsUses() {
        let s = store(file: false)
        s.save(F.trashGrant())
        s.recordUse(id: "g1", at: F.now)
        s.revoke(id: "g1")
        #expect(s.grants.isEmpty)
        #expect(s.usesToday(id: "g1", at: F.now) == 0)
        s.revoke(id: "missing")
    }

    // expire

    @Test func expireMakesTheGrantExpiredNowButKeepsItListed() {
        let clock = Clock()
        let s = store(clock, file: false)
        s.save(F.trashGrant())
        clock.date = F.now.addingTimeInterval(100)
        s.expire(id: "g1")
        #expect(s.grants.count == 1)
        #expect(s.grants[0].constraints.expiresAt == clock.date)
        #expect(s.grants[0].isExpired(at: clock.date))
        #expect(s.active(for: .deleteTrash, at: clock.date).isEmpty)
        #expect(!s.grants[0].isExpired(at: F.now))
    }

    @Test func anExpiredGrantIsNotUsedByTheMatcher() {
        let clock = Clock()
        let s = store(clock, file: false)
        s.save(F.trashGrant())
        clock.date = F.now.addingTimeInterval(1)
        s.expire(id: "g1")
        let ctx = GrantContext(autonomy: .useGrants, now: clock.date.addingTimeInterval(1))
        let d = GrantMatcher.decide(F.trashRequest(), grants: s.grants, context: ctx)
        guard case .skipped(let why) = d else { Issue.record("must be skipped"); return }
        #expect(why.first?.contains("expired") == true)
    }

    @Test func activeListsOnlyUnexpiredGrantsOfTheClass() {
        let s = store(file: false)
        s.save(F.trashGrant(id: "a"))
        s.save(F.trashGrant(id: "b", .init(expiresAt: F.now.addingTimeInterval(-1))))
        s.save(F.grant(.sendEmail, .app("com.apple.mail"), id: "c"))
        #expect(s.active(for: .deleteTrash, at: F.now).map(\.id) == ["a"])
        #expect(s.active(for: .sendEmail, at: F.now).map(\.id) == ["c"])
        #expect(s.active(for: .shareFile, at: F.now).isEmpty)
    }

    @Test func expireOfAnUnknownIDDoesNothing() {
        let s = store(file: false)
        s.expire(id: "nope")
        #expect(s.grants.isEmpty)
    }

    // uses

    @Test func recordUseCountsAndStampsTheGrant() {
        let s = store(file: false)
        s.save(F.trashGrant())
        let updated = s.recordUse(id: "g1", at: F.now)
        #expect(updated?.uses == 1)
        #expect(updated?.lastUsedAt == F.now)
        #expect(s.recordUse(id: "g1", at: F.now.addingTimeInterval(60))?.uses == 2)
        #expect(s.grants[0].lastUsedAt == F.now.addingTimeInterval(60))
    }

    @Test func recordUseOfAnUnknownGrantCreatesNothing() {
        let s = store(file: false)
        #expect(s.recordUse(id: "ghost", at: F.now) == nil)
        #expect(s.grants.isEmpty)
        #expect(s.usesToday(id: "ghost", at: F.now) == 0)
    }

    @Test func usesTodayCoversTheLastTwentyFourHours() {
        let s = store(file: false)
        s.save(F.trashGrant())
        s.recordUse(id: "g1", at: F.now)
        s.recordUse(id: "g1", at: F.now.addingTimeInterval(3600))
        #expect(s.usesToday(id: "g1", at: F.now.addingTimeInterval(7200)) == 2)
        #expect(s.usesToday(id: "g1", at: F.now.addingTimeInterval(24 * 3600)) == 1)
        #expect(s.usesToday(id: "g1", at: F.now.addingTimeInterval(24 * 3600 + 3600)) == 0)
        #expect(s.grants[0].uses == 2)
    }

    @Test func aUseInTheFutureOfTheQueryIsNotCounted() {
        let s = store(file: false)
        s.save(F.trashGrant())
        s.recordUse(id: "g1", at: F.now.addingTimeInterval(100))
        #expect(s.usesToday(id: "g1", at: F.now) == 0)
    }

    @Test func theDailyCapStopsMatchingAfterThatManyUses() {
        let s = store(file: false)
        s.save(F.trashGrant(.init(maxPerDay: 2)))
        func decide(at t: TimeInterval) -> GrantDecision {
            let date = F.now.addingTimeInterval(t)
            let uses = s.usesToday(id: "g1", at: date)
            let ctx = GrantContext(autonomy: .useGrants, usesToday: { _ in uses }, now: date)
            return GrantMatcher.decide(F.trashRequest(), grants: s.grants, context: ctx)
        }
        #expect(decide(at: 0).grant != nil)
        s.recordUse(id: "g1", at: F.now)
        #expect(decide(at: 60).grant != nil)
        s.recordUse(id: "g1", at: F.now.addingTimeInterval(60))
        #expect(decide(at: 120).grant == nil)
        #expect(decide(at: 24 * 3600 + 30).grant != nil) // the first use left the window
    }

    // the file

    @Test func theFileRoundTripsGrantsUsesAndTheSchema() throws {
        let s = store()
        let g = F.trashGrant(.init(maxPerDay: 5, fileFilter: "pdf", expiresAt: F.now.addingTimeInterval(86_400), maxPerRun: 3, olderThanDays: 7))
        s.save(g)
        s.save(F.grant(.sendEmail, .app("com.apple.mail"), id: "m",
                       .init(recipientRule: "addresses", recipients: ["sam@example.com"], attachments: ["a.pdf"])))
        s.save(F.grant(.runShortcut, .shortcut("Log Water"), id: "s"))
        s.save(F.grant(.mcpCall, .mcpTool(server: "notes", tool: "add"), id: "t"))
        s.recordUse(id: "g1", at: F.now)
        s.recordUse(id: "g1", at: F.now.addingTimeInterval(10))

        let json = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(json.contains("\"qalm.grants/1\""))
        #expect(GrantStore.schema == "qalm.grants/1")

        let again = store(Clock(), file: true)
        #expect(again.grants.map(\.id) == s.grants.map(\.id))
        #expect(again.grants == s.grants)
        #expect(again.grant(id: "g1")?.uses == 2)
        #expect(again.usesToday(id: "g1", at: F.now.addingTimeInterval(20)) == 2)
    }

    @Test func revokeIsPersisted() {
        let s = store()
        s.save(F.trashGrant())
        s.revoke(id: "g1")
        #expect(store().grants.isEmpty)
    }

    @Test func expireIsPersisted() {
        let clock = Clock()
        let s = store(clock)
        s.save(F.trashGrant())
        s.expire(id: "g1")
        #expect(store(clock).grants[0].constraints.expiresAt == F.now)
    }

    @Test func theFileLivesUnderTheAutopilotFolder() {
        let u = GrantStore.url(in: URL(fileURLWithPath: "/Users/test/Library/Application Support/qalm", isDirectory: true))
        #expect(u.path == "/Users/test/Library/Application Support/qalm/Autopilot/grants.json")
    }

    @Test func aHandEditedFileCannotSmuggleInANeverGrantableGrant() throws {
        let good = F.trashGrant(id: "good")
        let bad: [AutonomyGrant] = [
            F.grant(.purchaseCommit, .app("com.apple.Safari"), id: "pay"),
            F.grant(.secretEntry, .app("com.apple.Safari"), id: "secret"),
            F.grant(.scheduleCreate, .app("com.apple.iCal"), id: "sched"),
            F.grant(.memoryWrite, .app("dev.qalm.qalm"), id: "mem"),
            F.grant("evil.class", .app("com.apple.mail"), id: "evil"),
            F.grant(.sendEmail, .app(AutopilotAppAccessDefaults.ownBundleID), id: "self"),
            F.grant(.settingsApp, .app("com.apple.systempreferences"), id: "sys"),
            F.grant(.deleteTrash, .site("example.com"), id: "kind"),
            F.grant(.writeLocal, .folder(F.desktop), id: "noneed"),
        ]
        try writeFile(grants: bad + [good])
        let s = store()
        #expect(s.grants.map(\.id) == ["good"])
        #expect(Set(s.grants.map(\.id)).isDisjoint(with: Set(bad.map(\.id))))
    }

    @Test func aFileWithAnotherSchemaLoadsNothing() throws {
        try writeFile(schema: "qalm.grants/2", grants: [F.trashGrant()])
        #expect(store().grants.isEmpty)
    }

    @Test func aCorruptFileLoadsNothingAndTheStoreStillWorks() throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: fileURL)
        let s = store()
        #expect(s.grants.isEmpty)
        #expect(s.save(F.trashGrant()) == nil)
        #expect(store().grants.count == 1)
    }

    @Test func aMissingFileIsAnEmptyStore() {
        #expect(store().grants.isEmpty)
    }

    @Test func oldUseTimesAreDroppedWhenTheFileIsWritten() throws {
        let s = store()
        s.save(F.trashGrant())
        s.recordUse(id: "g1", at: F.now.addingTimeInterval(-3 * 86_400))
        s.recordUse(id: "g1", at: F.now)
        let file = try JSONDecoder.iso.decode(GrantStore.File.self, from: Data(contentsOf: fileURL))
        #expect(file.uses["g1"]?.count == 1)
        #expect(file.grants[0].uses == 2)
    }

    @Test func anInMemoryStoreWritesNoFile() {
        let s = store(file: false)
        s.save(F.trashGrant())
        #expect(s.fileURL == nil)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    func writeFile(schema: String = GrantStore.schema, grants: [AutonomyGrant]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(GrantStore.File(schema: schema, grants: grants, uses: [:]))
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL)
    }
}

private extension JSONDecoder {
    static var iso: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
