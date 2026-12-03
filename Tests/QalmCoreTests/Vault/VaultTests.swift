import CryptoKit
import Foundation
import Testing
@testable import QalmCore

private let cfg = SealedRef(domain: .config, relativePath: "a/b.bin")
private let other = SealedRef(domain: .config, relativePath: "a/c.bin")
private let log = SealedRef(domain: .ledger, relativePath: "chain.log")
private let x = Data("x".utf8)

@Suite struct VaultBehaviourTests {
    @Test func roundTripsAcrossRelaunches() throws {
        let box = VaultBox()
        try box.vault().write(payload(70_000), to: cfg)
        #expect(try box.vault().read(cfg) == payload(70_000))
        #expect(try box.fileURL(cfg).path.hasSuffix("config/_/a/b.bin"))
        #expect(vaultError { _ = try box.vault().read(other) } == .missing)
    }

    @Test func constructingDoesNoWorkUntilFirstUse() throws {
        let box = VaultBox(), vault = Vault.at(box.root, keyRoot: box.keys)
        #expect(vault.state == .locked(.notOpened) && Vault.at(box.root, keyRoot: box.keys) === vault)
        _ = try vault.records(log)
        #expect(box.keys.derivations == 0 && !FileManager.default.fileExists(atPath: box.root.path))
        try vault.write(x, to: cfg)
        let first = box.keys.derivations
        _ = try vault.read(cfg)
        #expect(first > 0 && box.keys.derivations == first, "keys stay in memory while unlocked")
        vault.lock()
        #expect(vault.state == .locked(.requested))
        #expect(try vault.read(cfg) == x)
        #expect(box.keys.derivations == first + 1)
    }

    @Test func secondInstanceOnOneRootIsRefused() throws {
        let box = VaultBox(), a = box.vault()
        try a.write(x, to: cfg)
        let b = box.vault()
        #expect(vaultError { _ = try b.read(cfg) } == .busy)
        #expect(try a.read(cfg) == x)
    }

    @Test func screenLockBlocksUntilUnlock() throws {
        let box = VaultBox(), vault = box.vault(), center = NotificationCenter()
        vault.lockOnScreenLock(center: center)
        vault.lockOnScreenLock(center: center)
        try vault.write(x, to: cfg)
        center.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        let derived = box.keys.derivations
        #expect(vault.state == .locked(.screenLocked) && vaultError { _ = try vault.read(cfg) } == .locked)
        vault.lock(.requested)
        #expect(vaultError { _ = try vault.read(cfg) } == .locked && box.keys.derivations == derived, "no silent re-derivation")
        center.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        #expect(try vault.read(cfg) == x)
    }

    @Test func filesAndFoldersArePrivateAndBackupExcluded() throws {
        let box = VaultBox()
        try box.vault().write(x, to: cfg)
        let fm = FileManager.default
        #expect((try fm.attributesOfItem(atPath: box.fileURL(cfg).path)[.posixPermissions] as? Int) == 0o600)
        #expect((try fm.attributesOfItem(atPath: box.root.appendingPathComponent("config/_/a").path)[.posixPermissions] as? Int) == 0o700)
        #expect(try box.root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func pathsAreValidatedAndCaseFolded() throws {
        let box = VaultBox(), vault = box.vault()
        for p in ["../x", "/abs", "a/../b", "", "a//b", ".hidden", "a/key.qsl", "a/Key.QSL", "KEY.qsl"] {
            #expect(vaultError { try vault.write(Data(), to: SealedRef(domain: .config, relativePath: p)) } == .invalidPath, "\(p)")
        }
        for id in ["..", "_", "Sites", "a/b"] {
            #expect(vaultError { try vault.write(Data(), to: SealedRef(domain: .tasks, scope: .task(TaskID(rawValue: id)), relativePath: "x")) } == .invalidPath)
        }
        #expect(vaultError { try vault.write(Data(), to: SealedRef(domain: .web, scope: .site("a/b"), relativePath: "x")) } == .invalidPath)
        let upper = SealedRef(domain: .tasks, scope: .task(TaskID(rawValue: "ABC")), relativePath: "Task.json")
        let lower = SealedRef(domain: .tasks, scope: .task(TaskID(rawValue: "abc")), relativePath: "task.json")
        try vault.write(x, to: upper)
        #expect(try vault.read(lower) == x, "one folder, one key, whatever the case")
        try vault.shred(.task(TaskID(rawValue: "Abc")))
        #expect(vaultError { _ = try vault.read(upper) } == .forgotten)
        #expect(vaultError { _ = try vault.read(SealedRef(domain: .config, relativePath: "a/b.bin", dataClass: .config)) } == .missing)
        try vault.write(x, to: cfg)
        #expect(vaultError { _ = try vault.read(SealedRef(domain: .config, relativePath: "a/b.bin", dataClass: .config)) } == .tampered)
    }

    @Test func codableRoundTripSchemaErrorAndCanary() throws {
        struct Note: Codable, Equatable { var text: String }
        let canary = "CANARY-7f3a-qalm-plaintext-marker"
        let box = VaultBox(), vault = box.vault()
        try vault.writeCodable(Note(text: canary), to: cfg)
        #expect(try vault.readCodable(Note.self, cfg) == Note(text: canary))
        #expect(vaultError { _ = try vault.readCodable([Int].self, cfg) } == .schema)
        _ = try vault.records(log).append(Data(canary.utf8))
        try vault.write(Data(canary.utf8), to: SealedRef(domain: .web, scope: .site("example.test"), relativePath: "jar"))
        let header = try JSONDecoder().decode(VaultFile.self, from: Data(contentsOf: box.vaultURL)).current
        let kek = box.keys.kek(header).withUnsafeBytes { Data($0) }
        for sub in FileManager.default.subpaths(atPath: box.root.path) ?? [] {
            guard let bytes = FileManager.default.contents(atPath: box.root.appendingPathComponent(sub).path) else { continue }
            for n in needles(canary) + [kek, Data(kek.base64EncodedString().utf8)] { #expect(bytes.range(of: n) == nil, "\(sub)") }
        }
    }

    @Test func recordsAppendRepairAndConcurrency() throws {
        let box = VaultBox()
        do {
            let records = try box.vault().records(log)
            for i in 0..<5 { #expect(try records.append(Data("r\(i)".utf8)).seq == UInt64(i)) }
            #expect(try records.head?.seq == 4)
        }
        let file = try box.fileURL(log)
        try (try Data(contentsOf: file) + Data("5 dG9ybg".utf8)).write(to: file)
        let vault = box.vault(), records = try vault.records(log)
        #expect(try records.readAll().status == .tornTail(dropped: 1))
        #expect(try records.append(Data("r5".utf8)).seq == 5, "a torn tail is repaired before appending")
        try (try Data(contentsOf: file) + Data("6 dG9ybg".utf8)).write(to: file)
        #expect(try records.append(Data("r6".utf8)).seq == 6, "a changed file is rescanned, not appended blindly")
        DispatchQueue.concurrentPerform(iterations: 40) { i in _ = try? records.append(Data("c\(i)".utf8)) }
        let scan = try records.readAll()
        #expect(scan.status == .intact && scan.records.count == 47 && scan.head?.seq == 46)
    }

    @Test func unreadableIsNeverTreatedAsAbsent() throws {
        let box = VaultBox(), id = TaskID(), task = SealedRef(domain: .tasks, scope: .task(id), relativePath: "t")
        do {
            let vault = box.vault()
            try vault.write(x, to: task)
            try vault.write(x, to: cfg)
            _ = try vault.records(log).append(x)
        }
        let key = box.root.appendingPathComponent("tasks/\(id.rawValue.lowercased())/key.qsl")
        let keyBytes = try Data(contentsOf: key), logBytes = try box.bytes(log)
        for url in [key, try box.fileURL(cfg), try box.fileURL(log)] { try box.chmod(url, 0) }
        defer { for url in [key, try? box.fileURL(cfg), try? box.fileURL(log)].compactMap({ $0 }) { try? box.chmod(url, 0o600) } }
        let vault = box.vault()
        #expect(vaultError { try vault.write(Data("new".utf8), to: task) } == .io)
        #expect(vaultError { _ = try vault.read(cfg) } == .io)
        #expect(vaultError { _ = try vault.records(log).append(x) } == .io)
        for url in [key, try box.fileURL(log)] { try box.chmod(url, 0o600) }
        #expect(try Data(contentsOf: key) == keyBytes && box.bytes(log) == logBytes, "nothing was replaced")
        #expect(try vault.read(task) == x)
    }

    @Test func shredDestroysKeysWithoutReusingEpochs() throws {
        let box = VaultBox(), id = TaskID()
        let task = SealedRef(domain: .tasks, scope: .task(id), relativePath: "task.json")
        let site = SealedRef(domain: .web, scope: .site("example.test"), relativePath: "jar")
        do {
            let vault = box.vault()
            for r in [cfg, task, site] { try vault.write(x, to: r) }
            try vault.shred(.task(id))
            #expect(vaultError { _ = try vault.read(task) } == .forgotten)
            try vault.write(Data("new".utf8), to: task)
            #expect(try vault.read(task) == Data("new".utf8), "a new key after Forget")
            try vault.shred(.site("example.test"))
            #expect(vaultError { _ = try vault.read(site) } == .forgotten)
            try vault.shred(.file(cfg))
            #expect(vaultError { _ = try vault.read(cfg) } == .missing)
            try vault.write(x, to: cfg)
            let old = try box.bytes(cfg)
            try vault.shred(.domain(.config))
            #expect(vaultError { _ = try vault.read(cfg) } == .forgotten)
            try vault.write(x, to: other)
            try box.replace(cfg, old)
            #expect(vaultError { _ = try vault.read(cfg) } == .forgotten, "a new domain key gets a new epoch")
        }
        #expect(vaultError { _ = try box.vault().read(cfg) } == .forgotten)
    }

    @Test func shredEverythingWorksEvenWithADamagedVaultFile() throws {
        let box = VaultBox()
        try box.vault().write(x, to: cfg)
        try Data("{ not json".utf8).write(to: box.vaultURL)
        try? FileManager.default.removeItem(at: box.root.appendingPathComponent("vault.json.prev"))
        let vault = box.vault()
        #expect(vaultError { _ = try vault.read(cfg) } == .tampered && vault.state == .unavailable(.tampered))
        try vault.shred(.everything)
        #expect(box.keys.secrets.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.root.path) == [".lock"])
        try vault.write(x, to: cfg)
        #expect(try vault.read(cfg) == x, "Start fresh works right away")
    }
}

@Suite struct VaultKeyLossTests {
    func seeded() throws -> VaultBox {
        let box = VaultBox()
        let vault = box.vault()
        try vault.write(payload(70_000), to: cfg)
        _ = try vault.records(log).append(x)
        return box
    }

    func expectKeyLost(_ vault: Vault) {
        #expect(vaultError { _ = try vault.read(cfg) } == .keyLost)
        #expect(vault.state == .unavailable(.keyLost))
        #expect(vaultError { _ = try vault.records(log).readAll() } == .keyLost)
        #expect(vaultError { try vault.write(Data(), to: cfg) } == .keyLost)
    }

    @Test func missingKeychainSecret() throws {
        let box = try seeded()
        box.keys.forget("seed-a-1")
        expectKeyLost(box.vault())
    }

    @Test func corruptedEnclaveBlob() throws {
        let box = try seeded()
        try box.editCurrent { $0["seBlob"] = Data(count: 32).base64EncodedString() }
        expectKeyLost(box.vault())
    }

    @Test func differentMac() throws {
        let box = try seeded()
        expectKeyLost(Vault(root: box.root, keyRoot: TestKeyRoot(seed: "seed-b", secrets: ["seed-a-1"])))
    }

    @Test func deletedVaultFileWithDataLeft() throws {
        let box = try seeded()
        for f in ["vault.json", "vault.json.prev"] { try? FileManager.default.removeItem(at: box.root.appendingPathComponent(f)) }
        expectKeyLost(box.vault())
    }

    @Test func oneDamagedSlotIsNotKeyLoss() throws {
        let box = try seeded()
        try box.editCurrent { current in
            var slots = current["slots"] as! [String: [[String: Any]]]
            slots["config"]![0]["wrapped"] = Data(count: 60).base64EncodedString()
            current["slots"] = slots
        }
        let vault = box.vault()
        #expect(vaultError { _ = try vault.read(cfg) } == .tampered)
        #expect(try vault.records(log).readAll().records == [x] && vault.state == .unlocked, "other domains still open")
    }

    @Test func keychainWrittenButNoVaultFileStartsClean() throws {
        let box = VaultBox()
        _ = try box.keys.provision(salt: Data(count: 16))
        try box.vault().write(x, to: cfg)
        #expect(try box.vault().read(cfg) == x && box.keys.secrets.count == 2)
    }

    @Test func keychainOnlyRootEndToEnd() throws {
        let secrets = FakeSecrets(), root = makeTempDirectory().appendingPathComponent("vault")
        let keyRoot = SecureEnclaveKeyRoot(secrets: secrets, useEnclave: false)
        try Vault(root: root, keyRoot: keyRoot).write(x, to: cfg)
        #expect(try Vault(root: root, keyRoot: keyRoot).read(cfg) == x)
        for account in try secrets.accounts() where account.hasPrefix("vault-secret-") { try secrets.delete(account: account) }
        let vault = Vault(root: root, keyRoot: keyRoot)
        #expect(vaultError { _ = try vault.read(cfg) } == .keyLost && vault.state == .unavailable(.keyLost))
    }
}

@Suite struct VaultCrashTests {
    @Test func partialWritesAndACorruptVaultFileRecover() throws {
        let box = VaultBox()
        try box.vault().write(Data("old".utf8), to: cfg)
        try box.vault().write(Data("older".utf8), to: other)
        try Data("{\"half".utf8).write(to: AtomicFile.partialURL(for: box.vaultURL))
        try Data("QSL1 torn".utf8).write(to: AtomicFile.partialURL(for: box.fileURL(cfg)))
        #expect(try box.vault().read(cfg) == Data("old".utf8))
        try box.vault().write(x, to: SealedRef(domain: .memory, relativePath: "m"))
        try Data("{ torn".utf8).write(to: box.vaultURL)
        #expect(try box.vault().read(cfg) == Data("old".utf8), "falls back to vault.json.prev")
        #expect(try JSONSerialization.jsonObject(with: Data(contentsOf: box.vaultURL)) is [String: Any], "vault.json restored")
        #expect(try box.vault().read(other) == Data("older".utf8), "a second launch opens from the restored file")
    }

    @Test func domainRotationSurvivesEveryKillPoint() throws {
        let box = VaultBox()
        let task = SealedRef(domain: .config, scope: .task(TaskID()), relativePath: "t")
        let cfgLog = SealedRef(domain: .config, relativePath: "events.log")
        do {
            let first = box.vault()
            try first.write(Data("f1".utf8), to: cfg)
            try first.write(Data("t1".utf8), to: task)
            _ = try first.records(cfgLog).append(Data("e0".utf8))
        }
        func check() throws {
            let v = box.vault()
            #expect(try v.read(cfg) == Data("f1".utf8))
            #expect(try v.read(task) == Data("t1".utf8))
            #expect(try v.records(cfgLog).readAll().records == [Data("e0".utf8)])
        }
        #expect(throws: ProbeKill.self) { try box.vault(killAt: "domain.slotAdded").rotateDomainKey(.config) }
        try check()
        try box.vault().write(Data("f2".utf8), to: other)
        #expect(throws: ProbeKill.self) { try box.vault(killAt: "domain.resealed").reseal(.config) }
        try check()
        try box.vault().reseal(.config)
        #expect((try box.current["slots"] as! [String: [[String: Any]]])["config"]?.map { $0["epoch"] as! Int } == [2])
        try check()
        #expect(try box.vault().read(other) == Data("f2".utf8))
        for ref in [cfg, cfgLog] {
            let data = try box.bytes(ref)
            let header = ref == cfgLog ? Data(base64Encoded: Data(data.prefix { $0 != 10 }))! : data
            #expect(try QSL1.Header(parsing: header).epoch == 2)
        }
    }

    @Test(arguments: ["kek.provisioned", "kek.written", "kek.verified", nil])
    func kekRotationSurvivesEveryKillPoint(point: String?) throws {
        let box = VaultBox()
        do {
            let v = box.vault()
            try v.write(x, to: cfg)
            _ = try v.records(log).append(x)
        }
        if point != nil { #expect(throws: ProbeKill.self) { try box.vault(killAt: point).rotateKEK() } } else { try box.vault().rotateKEK() }
        let reopened = box.vault()
        #expect(try reopened.read(cfg) == x)
        #expect(try reopened.records(log).readAll().records == [x])
        #expect(try box.vaultJSON["previous"] == nil, "no half-finished rotation remains")
        let kekID = try box.current["kekID"] as! String
        #expect(kekID == (point == "kek.provisioned" ? "seed-a-1" : "seed-a-2"))
        #expect(box.keys.secrets == [kekID], "no orphaned or stale secret")
    }

    @Test func kekRotationRollsBackWhenTheNewSecretIsGone() throws {
        let box = VaultBox()
        try box.vault().write(x, to: cfg)
        #expect(throws: ProbeKill.self) { try box.vault(killAt: "kek.written").rotateKEK() }
        box.keys.forget("seed-a-2")
        #expect(try box.vault().read(cfg) == x)
        let kekID = try box.current["kekID"] as! String
        #expect(kekID == "seed-a-1")
    }
}

@Suite struct VaultGoldenTests {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Vault/tree")
    static let task = SealedRef(domain: .tasks, scope: .task(TaskID(rawValue: "golden-task")), relativePath: "task.json")
    static let blob = SealedRef(domain: .config, relativePath: "golden.bin", dataClass: .config)
    static let records = SealedRef(domain: .ledger, relativePath: "golden.log")
    static let files = ["vault.json", "config/_/golden.bin", "ledger/_/golden.log", "tasks/golden-task/key.qsl", "tasks/golden-task/task.json"]

    @Test func knownAnswers() throws {
        let h = QSL1.Header(kind: .blob, dataClass: .privateData, fileID: Data(count: 16), keySalt: Data(0..<16), epoch: 1)
        let fk = Vault.fileKey(h, "config/_/a.bin", SymmetricKey(data: Data((0..<32).map { UInt8($0 * 7 % 256) })))
        #expect(fk.withUnsafeBytes { Data($0) } == hex("8c6ffd9f5de6d7cb63509047058e815ec53f597c22c7b8aaa143bdc6d16fab10"))
        #expect(Vault.slotAAD("config", 3) == Data("qalm.vault/1 dk config 3".utf8))
        #expect(try SealedRef(domain: .tasks, scope: .task(TaskID(rawValue: "T1")), relativePath: "Key.json").path() == "tasks/t1/key.json")
    }

    @Test func fixturesReproduceAndDecode() throws {
        let box = VaultBox(keys: TestKeyRoot(seed: "golden"))
        do {
            let vault = box.vault(random: SeededRandom("golden").source)
            try vault.write(Data("qalm golden blob\n".utf8) + payload(QSL1.chunkSize + 3), to: Self.blob)
            try vault.write(Data("{\"schema\":\"qalm.task/3\"}".utf8), to: Self.task)
            let log = try vault.records(Self.records)
            for r in ["first", "second", "third"] { _ = try log.append(Data(r.utf8)) }
        }
        for f in Self.files {
            let generated = try Data(contentsOf: box.root.appendingPathComponent(f)), fixture = Self.folder.appendingPathComponent(f)
            if ProcessInfo.processInfo.environment["QALM_REGEN_FIXTURES"] == "1" {
                try FileManager.default.createDirectory(at: fixture.deletingLastPathComponent(), withIntermediateDirectories: true)
                try generated.write(to: fixture)
            }
            #expect(try Data(contentsOf: fixture) == generated, "\(f) drifted from the format")
        }
        let root = makeTempDirectory().appendingPathComponent("vault")
        for f in Self.files {
            let dest = root.appendingPathComponent(f)
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: Self.folder.appendingPathComponent(f), to: dest)
        }
        let vault = Vault(root: root, keyRoot: TestKeyRoot(seed: "golden", secrets: ["golden-1"]))
        #expect(try vault.read(Self.blob) == Data("qalm golden blob\n".utf8) + payload(QSL1.chunkSize + 3))
        #expect(try vault.read(Self.task) == Data("{\"schema\":\"qalm.task/3\"}".utf8))
        let scan = try vault.records(Self.records).readAll()
        #expect(scan.status == .intact && scan.records == ["first", "second", "third"].map { Data($0.utf8) })
    }
}

@Suite struct VaultStateTextTests {
    @Test func everyStateHasPlainTextAndOneAction() {
        let states: [(VaultState, RecoveryAction)] = [(.unlocked, .none), (.locked(.notOpened), .none), (.locked(.requested), .none),
            (.locked(.screenLocked), .unlockMac), (.unavailable(.tampered), .startFresh), (.unavailable(.keyLost), .startFresh),
            (.unavailable(.newerFormat), .updateApp)]
        for (state, action) in states {
            #expect(state.userFacing.action == action && !state.userFacing.message.contains("/"), "\(state)")
        }
    }
}
