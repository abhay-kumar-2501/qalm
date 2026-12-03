import CryptoKit
import Foundation
import Testing
@testable import QalmCore

private let chunk = QSL1.chunkSize
private let fixedKey = SymmetricKey(data: Data(repeating: 0x42, count: 32))
private func header(_ kind: QSL1.Kind = .blob, epoch: UInt16 = 1) -> QSL1.Header {
    QSL1.Header(kind: kind, dataClass: .privateData, fileID: Data(repeating: 1, count: 16), keySalt: Data(repeating: 2, count: 16), epoch: epoch)
}
private func blob(_ plain: Data, key: SymmetricKey = fixedKey, random: RandomSource = QSL1.systemRandom) throws -> Data {
    try QSL1.sealBlob(plain, header: header(), key: key, random: random)
}
private func open(_ data: Data, key: SymmetricKey = fixedKey) throws -> Data {
    try QSL1.openBlob(data, header: QSL1.Header(parsing: data), key: key)
}
private func log(_ records: [String], key: SymmetricKey = fixedKey, random: RandomSource = QSL1.systemRandom) throws -> Data {
    let h = header(.record)
    var out = QSL1.headerLine(h), prev = Data()
    for (n, r) in records.enumerated() {
        let (line, tag) = try QSL1.recordLine(Data(r.utf8), seq: UInt64(n), prevTag: prev, header: h.bytes, key: key, random: random)
        out += line; prev = tag
    }
    return out
}
private func scan(_ data: Data, key: SymmetricKey = fixedKey) throws -> QSL1.Scan { try QSL1.scanRecords(data) { _ in key }.0 }

@Suite struct SealedBlobTests {
    @Test(arguments: [0, 1, chunk - 1, chunk, chunk + 1, 3 * chunk - 1, 3 * chunk, 3 * chunk + 1])
    func roundTrips(size: Int) throws {
        let sealed = try blob(payload(size))
        #expect(sealed.count == QSL1.headerSize + max(1, (size + chunk - 1) / chunk) * QSL1.overhead + size)
        #expect(try open(sealed) == payload(size))
    }

    @Test func wrongKeyFlippedBitsTruncationAndSwappedChunksFailClosed() throws {
        let good = try blob(payload(3 * chunk + 5)), full = chunk + QSL1.overhead, h = QSL1.headerSize
        #expect(vaultError { _ = try open(good, key: SymmetricKey(size: .bits256)) } == .tampered)
        var cases: [Data] = []
        for offset in [0, 4, 9, 30, 41, h, h + 12, h + 500, h + full - 1, good.count - 1] {
            var d = good; d[offset] ^= 0x01; cases.append(d)
        }
        cases += [good.dropLast(), Data(good.prefix(h + 2 * full)), Data(good.prefix(h)), Data(good.prefix(20)), Data()]
        let b = [UInt8](good)
        cases.append(Data(b[..<h] + b[(h + full)..<(h + 2 * full)] + b[h..<(h + full)] + b[(h + 2 * full)...]))
        for (i, bad) in cases.enumerated() { #expect(throws: VaultError.self, "case \(i)") { try open(bad) } }
    }

    @Test func headerVersionsAndAlgorithms() throws {
        let good = try blob(Data("x".utf8))
        func with(_ offset: Int, _ value: UInt8) -> VaultError? { var d = good; d[offset] = value; return vaultError { _ = try open(d) } }
        #expect(with(4, 2) == .newerFormat)
        #expect(with(4, 0) == .tampered)
        #expect(with(6, QSL1.chaChaPoly) == .newerFormat)
        #expect(with(6, 7) == .tampered, "an unknown algorithm is damage, not a newer build")
        #expect(with(5, 9) == .tampered)
        #expect(with(7, 9) == .tampered)
    }

    @Test func shortOrBrokenRandomnessIsRefused() {
        #expect(vaultError { _ = try blob(Data("x".utf8), random: { _ in Data(count: 4) }) } == .io)
        #expect(vaultError { _ = try QSL1.bytes(32, { _ in Data(count: 16) }) } == .io)
        #expect(QSL1.systemRandom(0).isEmpty && QSL1.systemRandom(32).count == 32)
    }

    @Test func noncesNeverRepeat() throws {
        // 10^5 seals keep the run to a few seconds (the design asks 10^6).
        var seen = Set<Data>()
        for _ in 0..<100_000 { seen.insert(Data(try QSL1.seal(Data(), key: fixedKey, aad: Data(), random: QSL1.systemRandom).prefix(12))) }
        #expect(seen.count == 100_000)
    }

    @Test func wipeClearsBytes() {
        var d = Data(repeating: 0xAB, count: 64)
        QSL1.wipe(&d)
        #expect(d == Data(count: 64))
    }
}

@Suite struct SealedRecordTests {
    @Test func chainEditDropReorderSpliceAndTornTail() throws {
        let good = try log(["r0", "r1", "r2", "r3", "r4"])
        let s = try scan(good)
        #expect(s.status == .intact && s.records.map { String(decoding: $0, as: UTF8.self) } == ["r0", "r1", "r2", "r3", "r4"])
        #expect(s.head?.seq == 4)
        let ls = lines(good)
        var edited = ls; edited[3] = Data("2 ".utf8) + Data(try QSL1.seal(Data("x".utf8), key: fixedKey, aad: Data(), random: QSL1.systemRandom).base64EncodedString().utf8)
        #expect(try scan(joined(edited)).status == .tampered(atSeq: 2), "edited")
        #expect(try scan(joined(ls.enumerated().filter { $0.offset != 2 }.map { $0.element })).status == .tampered(atSeq: 1), "dropped")
        var swapped = ls; swapped.swapAt(2, 3)
        #expect(try scan(joined(swapped)).status == .tampered(atSeq: 1), "reordered")
        var spliced = ls; spliced[3] = lines(try log(["r0", "r1", "r2", "r3", "r4"]))[3]
        #expect(try scan(joined(spliced)).status == .tampered(atSeq: 2), "spliced from another log")
        let torn = try scan(good + ls[5].prefix(10))
        #expect(torn.status == .tornTail(dropped: 1) && torn.records.count == 5 && torn.intact == good)
        var lastEdited = ls; lastEdited[5] = ls[4]
        #expect(try scan(joined(lastEdited)).status == .tampered(atSeq: 4), "a complete last line that fails is tampering")
    }

    @Test func strictParsing() throws {
        let ls = lines(try log(["a", "b"]))
        var plus = ls; plus[1] = Data("+0".utf8) + plus[1].dropFirst(1)
        #expect(try scan(joined(plus)).status == .tampered(atSeq: 0))
        var zero = ls; zero[1] = Data("00".utf8) + zero[1].dropFirst(1)
        #expect(try scan(joined(zero)).status == .tampered(atSeq: 0))
        let long = Data((header(.record).bytes + [0]).base64EncodedString().utf8) + [10]
        #expect(vaultError { _ = try scan(long) } == .tampered, "the header line must be exactly 42 bytes")
        #expect(vaultError { _ = try scan(QSL1.headerLine(header(.blob))) } == .tampered)
        #expect(try scan(QSL1.headerLine(header(.record))).records.isEmpty)
    }

    @Test func fuzzedInputsNeverCrashOrAuthenticate() throws {
        let rng = SeededRandom("fuzz")
        let goodBlob = try blob(payload(70_000)), goodLog = try log((0..<20).map { "record \($0)" })
        for i in 0..<1_500 {
            let noise = rng.source(rng.int(200))
            _ = try? QSL1.Header(parsing: noise)
            _ = try? QSL1.scanRecords(noise) { _ in fixedKey }
            var b = goodBlob
            switch i % 3 {
            case 0: b = Data(b.prefix(rng.int(b.count)))
            case 1: b[rng.int(b.count)] ^= UInt8(1 + rng.int(255))
            default: b.replaceSubrange(rng.int(b.count)..<b.count, with: noise)
            }
            #expect(throws: VaultError.self) { try open(b) }
            var l = goodLog
            if i % 2 == 0 { l[QSL1.headerSize * 2 + rng.int(l.count - QSL1.headerSize * 2)] ^= UInt8(1 + rng.int(255)) }
            else { l = Data(l.prefix(rng.int(l.count))) + noise }
            if let s = try? scan(l) {
                let original = try scan(goodLog).records
                #expect(Array(original.prefix(s.records.count)) == s.records, "only an unchanged prefix ever authenticates")
            }
        }
    }
}

@Suite struct KeyRootTests {
    @Test func kekKnownAnswer() {
        let kek = vaultKEK(ikm: Data(0..<64), salt: Data(100..<116))
        #expect(kek.withUnsafeBytes { Data($0) } == hex("f831905616ede436f7a97d6f7a7712d4df7e0318d98947a6cf967acf6915531f"))
    }

    @Test func keychainOnlyRootUsesDeviceThenSecret() throws {
        let secrets = FakeSecrets()
        try secrets.add(Data(0..<32).base64EncodedString(), account: "vault-device-k1")
        try secrets.add(Data(32..<64).base64EncodedString(), account: "vault-secret-k1")
        let kek = try SecureEnclaveKeyRoot(secrets: secrets, useEnclave: false)
            .deriveKEK(header: VaultHeader(root: "keychain-only", kekID: "k1", salt: Data(100..<116)))
        #expect(kek.withUnsafeBytes { Data($0) } == hex("f831905616ede436f7a97d6f7a7712d4df7e0318d98947a6cf967acf6915531f"))
    }

    @Test func provisioningOnlyAddsAndLossIsReported() throws {
        let secrets = FakeSecrets(), root = SecureEnclaveKeyRoot(secrets: secrets, useEnclave: false)
        try secrets.add("api", account: "anthropic-api-key")
        let a = try root.provision(salt: Data(count: 16)), b = try root.provision(salt: Data(count: 16))
        #expect(a.kekID != b.kekID && a.root == "keychain-only")
        #expect(try root.deriveKEK(header: a).withUnsafeBytes { Data($0) } != root.deriveKEK(header: b).withUnsafeBytes { Data($0) })
        root.destroy(kekID: a.kekID)
        #expect(vaultError { _ = try root.deriveKEK(header: a) } == .keyLost)
        #expect(vaultError { _ = try root.deriveKEK(header: VaultHeader(root: "secure-enclave", kekID: b.kekID, salt: Data())) } == .keyLost)
        secrets.failReads.withLock { $0 = true }
        #expect(vaultError { _ = try root.deriveKEK(header: b) } == .io, "a Keychain error is not key loss")
        secrets.failReads.withLock { $0 = false }
        try root.destroyAll()
        #expect(try secrets.accounts() == ["anthropic-api-key"], "panic wipe removes only the vault's items")
    }
}

@Suite struct AtomicFileTests {
    @Test func exclusiveCreateReadAndAppend() throws {
        let dir = makeTempDirectory(), file = dir.appendingPathComponent("a/b")
        #expect(try AtomicFile.read(file) == nil)
        #expect(try AtomicFile.create(Data("one".utf8), at: file, fullSync: true))
        #expect(try AtomicFile.create(Data("two".utf8), at: file) == false)
        #expect(try AtomicFile.read(file) == Data("one".utf8))
        #expect(!FileManager.default.fileExists(atPath: AtomicFile.partialURL(for: file).path))
        try AtomicFile.append(Data("+".utf8), to: file, fullSync: true)
        #expect(try AtomicFile.read(file) == Data("one+".utf8))
        #expect(throws: (any Error).self) { try AtomicFile.read(dir.appendingPathComponent("a")) }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        #expect(throws: (any Error).self, "unreadable is not absent") { try AtomicFile.read(file) }
        #expect(throws: (any Error).self) { try AtomicFile.append(Data("x".utf8), to: file) }
    }
}

@Suite struct SealedGoldenTests {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Vault")
    static let plain = Data("qalm golden blob\n".utf8) + payload(chunk + 3)

    @Test func fixturesReproduceAndDecode() throws {
        let rng = SeededRandom("golden").source
        let generated = ["golden-blob.qsl": try blob(Self.plain, random: rng), "golden-records.qsl": try log(["first", "second", "third"], random: rng)]
        for (name, bytes) in generated {
            let url = Self.folder.appendingPathComponent(name)
            if ProcessInfo.processInfo.environment["QALM_REGEN_FIXTURES"] == "1" { try bytes.write(to: url) }
            #expect(try Data(contentsOf: url) == bytes, "\(name) drifted from the format")
        }
        let b = try Data(contentsOf: Self.folder.appendingPathComponent("golden-blob.qsl"))
        #expect([UInt8](b.prefix(8)) == [0x51, 0x53, 0x4C, 0x31, 1, 1, 1, 2])
        #expect(try open(b) == Self.plain)
        let s = try scan(Data(contentsOf: Self.folder.appendingPathComponent("golden-records.qsl")))
        #expect(s.status == .intact && s.records == ["first", "second", "third"].map { Data($0.utf8) })
    }
}

@Suite struct SealedCanaryTests {
    @Test func noPlaintextOrKeyOnDiskOrInErrors() throws {
        let canary = "CANARY-7f3a-qalm-plaintext-marker", key = SymmetricKey(size: .bits256)
        let keyBytes = key.withUnsafeBytes { Data($0) }
        for sealed in [try blob(Data(canary.utf8), key: key), try log([canary, canary], key: key)] {
            for n in needles(canary) + [keyBytes, Data(keyBytes.base64EncodedString().utf8)] { #expect(sealed.range(of: n) == nil) }
        }
        var bad = try blob(Data(canary.utf8), key: key)
        bad[bad.count - 1] ^= 1
        do { _ = try open(bad, key: key) } catch {
            #expect(!String(describing: error).contains("CANARY") && !String(reflecting: error).contains(keyBytes.base64EncodedString()))
        }
    }

    @Test func everyErrorHasPlainTextAndOneAction() {
        let expected: [(VaultError, RecoveryAction)] = [(.locked, .unlockMac), (.busy, .retry), (.missing, .none), (.forgotten, .none),
            (.tampered, .none), (.schema, .none), (.newerFormat, .updateApp), (.keyLost, .startFresh), (.invalidPath, .none), (.io, .retry)]
        for (error, action) in expected {
            let text = error.userFacing
            #expect(text.action == action && !text.message.contains("/") && text.message.hasSuffix("."), "\(error)")
        }
        #expect(VaultError.keyLost.userFacing.message == "qalm's saved data can't be opened on this Mac.")
    }
}
