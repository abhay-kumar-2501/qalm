import CryptoKit
import Darwin
import Foundation
import Synchronization

/// Open set: a new feature adds a constant, not a case.
public struct StoreDomain: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let tasks = Self(rawValue: "tasks"), clipboard = Self(rawValue: "clipboard"), memory = Self(rawValue: "memory"),
                      web = Self(rawValue: "web"), config = Self(rawValue: "config"), ledger = Self(rawValue: "ledger")
}
public enum KeyScope: Sendable, Hashable { case domain, task(TaskID), site(String) }
public struct SealedRef: Sendable, Hashable {
    public let domain: StoreDomain, scope: KeyScope, relativePath: String, dataClass: DataClass
    public init(domain: StoreDomain, scope: KeyScope = .domain, relativePath: String, dataClass: DataClass = .privateData) {
        (self.domain, self.scope, self.relativePath, self.dataClass) = (domain, scope, relativePath, dataClass)
    }
}
public enum ShredTarget: Sendable { case file(SealedRef), task(TaskID), site(String), domain(StoreDomain), everything }
public enum LockReason: Sendable, Equatable { case notOpened, requested, screenLocked }
public enum VaultState: Sendable, Equatable { case unlocked, locked(LockReason), unavailable(VaultError) }

extension VaultState {
    public var userFacing: (message: String, action: RecoveryAction) {
        switch self {
        case .unlocked, .locked(.notOpened), .locked(.requested): ("Your data is encrypted on this Mac.", .none)
        case .locked(.screenLocked): ("Unlock your Mac to open qalm's saved data.", .unlockMac)
        case .unavailable(.tampered): ("qalm's saved data was changed outside qalm and can't be trusted.", .startFresh)
        case .unavailable(let e): e.userFacing
        }
    }
}

public protocol SealedRecordLog: Sendable {
    func append(_ record: Data) throws -> RecordReceipt
    func readAll() throws -> RecordScan
    var head: RecordReceipt? { get throws }
}

public protocol SealedStoring: Sendable {
    func read(_ ref: SealedRef) throws -> Data
    func write(_ data: Data, to ref: SealedRef) throws
    func records(_ ref: SealedRef) throws -> any SealedRecordLog
    func shred(_ target: ShredTarget) throws
    var state: VaultState { get }
}

extension SealedStoring {
    public func readCodable<T: Decodable>(_ type: T.Type, _ ref: SealedRef) throws -> T {
        do { return try JSONDecoder().decode(type, from: read(ref)) } catch is DecodingError { throw VaultError.schema }
    }
    public func writeCodable<T: Encodable>(_ value: T, to ref: SealedRef) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(value) else { throw VaultError.schema }
        try write(data, to: ref)
    }
}

/// In-memory keys, never Codable or printable. `wipe` drops them (CryptoKit zeroises a
/// SymmetricKey's storage on release); transient Data copies are cleared with `QSL1.wipe`.
final class KeyRing {
    var kek: SymmetricKey?
    var domains: [String: [UInt16: SymmetricKey]] = [:], damaged: Set<String> = []
    var scoped: [String: SymmetricKey] = [:]
    var logs: [String: (header: QSL1.Header, key: SymmetricKey, head: RecordReceipt?, size: Int)] = [:]
    func wipe() { kek = nil; domains = [:]; damaged = []; scoped = [:]; logs = [:] }
}

struct VaultFile: Codable {
    var format = "qalm.vault/1", version = 1
    var current: VaultHeader
    var previous: VaultHeader?
}

/// Sealed storage (security design 3.3). One instance per root per process (`Vault.at`), and a
/// `flock` on `root/.lock` keeps other processes out. Constructing it does no IO; keys are
/// derived on first use and dropped by `lock()`.
public final class Vault: SealedStoring, Sendable {
    public let root: URL
    let keyRoot: any KeyRoot, random: RandomSource
    /// Test-only crash points; a throwing probe stops the operation there.
    let probe: (@Sendable (String) throws -> Void)?
    private struct Inner { var file: VaultFile?, saved: Data?, lockFD: Int32 = -1, ring = KeyRing(), status = VaultState.locked(.notOpened) }
    private let inner = Mutex(Inner())
    private let observing = Mutex(false)
    private final class Weak { weak var vault: Vault?; init(_ v: Vault) { vault = v } }
    private static let registry = Mutex<[String: Weak]>([:])
    private static let checkAAD = Data("qalm.vault/1 check".utf8)

    /// The one vault for `root` in this process.
    public static func at(_ root: URL, keyRoot: any KeyRoot) -> Vault {
        registry.withLock { r in
            let key = root.standardizedFileURL.path
            if let v = r[key]?.vault { return v }
            let v = Vault(root: root, keyRoot: keyRoot)
            r[key] = Weak(v)
            return v
        }
    }

    init(root: URL, keyRoot: any KeyRoot, random: @escaping RandomSource = QSL1.systemRandom,
         probe: (@Sendable (String) throws -> Void)? = nil) {
        (self.root, self.keyRoot, self.random, self.probe) = (root, keyRoot, random, probe)
    }

    deinit { inner.withLock { if $0.lockFD >= 0 { close($0.lockFD) } } }

    public var state: VaultState { inner.withLock { $0.status } }

    /// Drops every key. After a screen lock nothing re-derives keys until `unlock()`.
    public func lock(_ reason: LockReason = .requested) {
        inner.withLock { s in
            s.ring.wipe()
            switch s.status {
            case .unavailable: break
            case .locked(.screenLocked) where reason != .screenLocked: break
            default: s.status = .locked(reason)
            }
        }
    }

    public func unlock() { inner.withLock { if $0.status == .locked(.screenLocked) { $0.status = .locked(.requested) } } }

    /// Locks on screen lock and allows re-derivation on unlock. Registers once; no timer.
    public func lockOnScreenLock(center: NotificationCenter = DistributedNotificationCenter.default()) {
        guard observing.withLock({ done in defer { done = true }; return !done }) else { return }
        _ = center.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: nil) { [weak self] _ in
            self?.lock(.screenLocked)
        }
        _ = center.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: nil) { [weak self] _ in
            self?.unlock()
        }
    }

    public func read(_ ref: SealedRef) throws -> Data {
        try locked { s in
            try open(&s)
            let path = try ref.path()
            guard let data = try read(path) else { throw VaultError.missing }
            let h = try QSL1.Header(parsing: data)
            guard h.kind == .blob, h.dataClass == ref.dataClass else { throw VaultError.tampered }
            return try QSL1.openBlob(data, header: h, key: Self.fileKey(h, path, parent(ref, h.epoch, &s).1))
        }
    }

    public func write(_ data: Data, to ref: SealedRef) throws {
        try locked { s in
            try open(&s)
            let path = try ref.path(), (epoch, pk) = try parent(ref, nil, &s), h = try newHeader(.blob, ref.dataClass, epoch)
            try put(QSL1.sealBlob(data, header: h, key: Self.fileKey(h, path, pk), random: random), path)
            s.ring.logs[path] = nil
        }
    }

    public func records(_ ref: SealedRef) throws -> any SealedRecordLog {
        _ = try ref.path()
        return VaultRecordLog(vault: self, ref: ref)
    }

    func append(_ record: Data, _ ref: SealedRef) throws -> RecordReceipt {
        try locked { s in
            try open(&s)
            let path = try ref.path(), fileURL = url(path)
            if let log = s.ring.logs[path], log.size != size(fileURL) { s.ring.logs[path] = nil }
            if s.ring.logs[path] == nil { try loadLog(ref, path, &s) }
            let log = s.ring.logs[path]!, seq = log.head.map { $0.seq + 1 } ?? 0
            let (line, tag) = try QSL1.recordLine(record, seq: seq, prevTag: log.head?.tag ?? Data(), header: log.header.bytes,
                                                  key: log.key, random: random)
            do { try AtomicFile.append(line, to: fileURL, fullSync: true) } catch { s.ring.logs[path] = nil; throw VaultError.io }
            let receipt = RecordReceipt(seq: seq, tag: tag)
            s.ring.logs[path] = (log.header, log.key, receipt, log.size + line.count)
            return receipt
        }
    }

    func scan(_ ref: SealedRef) throws -> RecordScan {
        try locked { s in
            try open(&s)
            let path = try ref.path()
            guard let data = try read(path) else { return RecordScan(records: [], status: .intact, head: nil) }
            let scan = try QSL1.scanRecords(data) { try Self.fileKey($0, path, parent(ref, $0.epoch, &s).1) }.0
            guard scan.header.dataClass == ref.dataClass else { throw VaultError.tampered }
            return RecordScan(records: scan.records, status: scan.status, head: scan.head)
        }
    }

    func cachedHead(_ ref: SealedRef) throws -> RecordReceipt?? {
        let path = try ref.path()
        return inner.withLock { s in s.ring.logs[path].flatMap { $0.size == size(url(path)) ? .some($0.head) : nil } }
    }

    public func shred(_ target: ShredTarget) throws {
        try locked { s in
            try acquireLock(&s)
            s.ring.logs = [:]
            switch target {
            case .file(let ref): try remove(ref.path())
            case .task(let id): try forget(SealedRef(domain: .tasks, scope: .task(id), relativePath: "x").scopeDir!, &s)
            case .site(let name): try forget(SealedRef(domain: .web, scope: .site(name), relativePath: "x").scopeDir!, &s)
            case .domain(let domain):
                try open(&s)
                let d = SealedRef.fold(domain.rawValue)
                var f = s.file!
                f.current.slots[d] = nil
                f.previous?.slots[d] = nil
                try save(f, &s)
                try remove("vault.json.prev")
                s.ring.domains[d] = nil
                s.ring.damaged.remove(d)
                s.ring.scoped = s.ring.scoped.filter { !$0.key.hasPrefix(d + "/") }
            case .everything:
                for h in [s.file?.current, s.file?.previous].compactMap({ $0 }) { keyRoot.destroy(kekID: h.kekID) }
                try keyRoot.destroyAll()
                let items: [String]
                do { items = try FileManager.default.contentsOfDirectory(atPath: root.path) } catch { items = [] }
                for item in items where item != ".lock" { try remove(item) }
                s.ring.wipe(); s.file = nil; s.saved = nil; s.status = .locked(.notOpened)
            }
        }
    }

    /// Adds the next epoch's slot for `domain`; new files use it, older files open by their header epoch.
    public func rotateDomainKey(_ domain: StoreDomain) throws {
        try locked { s in
            try open(&s)
            _ = try addSlot(SealedRef.fold(domain.rawValue), &s)
            try probe?("domain.slotAdded")
        }
    }

    /// Re-seals every file of `domain` under an older epoch (one atomic rename each), then drops the
    /// older slots. A file that cannot be re-sealed keeps its slot.
    public func reseal(_ domain: StoreDomain) throws {
        let fm = FileManager.default, d = SealedRef.fold(domain.rawValue)
        try locked { s in
            try open(&s)
            guard let cur = s.ring.domains[d]?.keys.max(), let ck = s.ring.domains[d]?[cur] else { return }
            s.ring.logs = [:]
            var clean = true
            for sub in fm.subpaths(atPath: url(d).path) ?? [] where !(sub as NSString).lastPathComponent.hasPrefix(".") {
                let path = d + "/" + sub
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: url(path).path, isDirectory: &isDir), !isDir.boolValue,
                      let data = try read(path), let first = data.first else { continue }
                do {
                    let isBlob = first == UInt8(ascii: "Q")
                    let h = try QSL1.Header(parsing: isBlob ? data : Data(base64Encoded: Data(data.prefix { $0 != 10 })) ?? Data())
                    guard h.epoch != 0, h.epoch < cur else { continue }
                    let old = try domainKey(d, h.epoch, &s).1, nh = try newHeader(h.kind, h.dataClass, cur), fk = Self.fileKey(nh, path, ck)
                    if isBlob {
                        var plain = try QSL1.openBlob(data, header: h, key: Self.fileKey(h, path, old))
                        defer { QSL1.wipe(&plain) }
                        try put(QSL1.sealBlob(plain, header: nh, key: fk, random: random), path, full: h.kind == .key)
                    } else {
                        let scan = try QSL1.scanRecords(data) { Self.fileKey($0, path, old) }.0
                        guard case .intact = scan.status else { clean = false; continue }
                        var out = QSL1.headerLine(nh), prev = Data()
                        for (n, r) in scan.records.enumerated() {
                            let (line, tag) = try QSL1.recordLine(r, seq: UInt64(n), prevTag: prev, header: nh.bytes, key: fk, random: random)
                            out += line; prev = tag
                        }
                        try put(out, path, full: true)
                    }
                    try probe?("domain.resealed")
                } catch let e as VaultError where e != .io { clean = false }
            }
            guard clean else { return }
            var f = s.file!
            f.current.slots[d]?.removeAll { $0.epoch < cur }
            try save(f, &s)
            s.ring.domains[d] = [cur: ck]
        }
    }

    /// New Keychain secret (and SE key) → slots rewrapped under the new KEK with the old set kept
    /// as `previous` → verify → drop `previous` → destroy the old secret. `open` finishes or rolls
    /// back a rotation interrupted at any step.
    public func rotateKEK() throws {
        try locked { s in
            var fresh: String?
            do {
                try open(&s)
                guard s.ring.damaged.isEmpty else { throw VaultError.tampered }
                var f = s.file!
                let old = f.current
                var next = try provision()
                fresh = next.kekID
                try probe?("kek.provisioned")
                let kek = try keyRoot.deriveKEK(header: next)
                next.epochs = old.epochs
                for (d, keys) in s.ring.domains {
                    next.slots[d] = try keys.keys.sorted().map { KeySlot(epoch: $0, wrapped: try wrap(keys[$0]!, d, $0, kek)) }
                }
                (f.previous, f.current) = (old, next)
                try save(f, &s)
                fresh = nil
                try probe?("kek.written")
                let check = try unwrapAll(next, keyRoot.deriveKEK(header: next))
                guard check.damaged.isEmpty, check.keys.mapValues({ $0.mapValues(bytes) }) == s.ring.domains.mapValues({ $0.mapValues(bytes) })
                else { throw VaultError.tampered }
                try probe?("kek.verified")
                f.previous = nil
                try save(f, &s)
                s.ring.kek = kek
                keyRoot.destroy(kekID: old.kekID)
            } catch {
                if let fresh { keyRoot.destroy(kekID: fresh) }
                s.ring.wipe(); s.file = nil
                throw error
            }
        }
    }

    // Internals below run with `inner` held.

    private func locked<T: Sendable>(_ body: (inout Inner) throws -> T) throws -> T {
        do { return try inner.withLock { try body(&$0) } } catch let e as VaultError { throw e } catch { throw probe != nil ? error : VaultError.io }
    }

    private func url(_ path: String) -> URL { root.appendingPathComponent(path) }
    private func bytes(_ k: SymmetricKey) -> Data { k.withUnsafeBytes { Data($0) } }
    private func size(_ u: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? -1 }

    private func read(_ path: String) throws -> Data? {
        do { return try AtomicFile.read(url(path)) } catch { throw VaultError.io }
    }

    private func open(_ s: inout Inner) throws {
        if s.status == .locked(.screenLocked) { throw VaultError.locked }
        if case .unavailable(let e) = s.status { throw e }
        if s.ring.kek != nil, s.file != nil { return }
        do {
            try acquireLock(&s)
            var keepPrev = true, file: VaultFile
            if let cached = s.file { file = cached } else if let loaded = try load(&s, &keepPrev) { file = loaded } else { file = try create(&s) }
            if let prev = file.previous {
                let ok: Bool
                do { ok = try unwrapAll(file.current, keyRoot.deriveKEK(header: file.current)).damaged.isEmpty } catch VaultError.keyLost { ok = false }
                if !ok { keyRoot.destroy(kekID: file.current.kekID); file.current = prev }
                file.previous = nil
                try save(file, &s)
                if ok { keyRoot.destroy(kekID: prev.kekID) }
            }
            let kek = try keyRoot.deriveKEK(header: file.current), keys = try unwrapAll(file.current, kek)
            (s.ring.domains, s.ring.damaged, s.ring.kek, s.file, s.status) = (keys.keys, keys.damaged, kek, file, .unlocked)
            if !keepPrev { try remove("vault.json.prev") }
        } catch {
            s.ring.wipe(); s.file = nil
            let e = error as? VaultError ?? .io
            if [.keyLost, .tampered, .newerFormat].contains(e) { s.status = .unavailable(e) }
            throw e
        }
    }

    private func acquireLock(_ s: inout Inner) throws {
        guard s.lockFD < 0 else { return }
        do { try makeDirectory(root) } catch { throw VaultError.io }
        let fd = Darwin.open(url(".lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw VaultError.io }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); throw VaultError.busy }
        s.lockFD = fd
    }

    /// vault.json, or `.prev` when the main file is unreadable (then restored from it).
    private func load(_ s: inout Inner, _ keepPrev: inout Bool) throws -> VaultFile? {
        let main = try read("vault.json"), prev = try read("vault.json.prev")
        guard let data = main ?? prev else { return nil }
        struct Probe: Decodable { var version: Int }
        if let p = try? JSONDecoder().decode(Probe.self, from: data), p.version > 1 { throw VaultError.newerFormat }
        func decode(_ d: Data?) -> VaultFile? {
            d.flatMap { try? JSONDecoder().decode(VaultFile.self, from: $0) }.flatMap { $0.format == "qalm.vault/1" ? $0 : nil }
        }
        if let f = decode(main) { (s.saved, keepPrev) = (main, false); return f }
        guard let p = prev, let f = decode(p) else { throw VaultError.tampered }
        try put(p, "vault.json", full: true)
        s.saved = p
        return f
    }

    private func create(_ s: inout Inner) throws -> VaultFile {
        let items: [String]
        do { items = try FileManager.default.contentsOfDirectory(atPath: root.path) } catch { throw VaultError.io }
        if items.contains(where: { !$0.hasPrefix(".") }) { throw VaultError.keyLost }
        try? (root as NSURL).setResourceValue(true, forKey: .isExcludedFromBackupKey)
        let file = VaultFile(current: try provision())
        do {
            let data = try encode(file)
            guard try createExclusive(data, "vault.json") else { throw VaultError.busy }
            s.saved = data
            return file
        } catch {
            keyRoot.destroy(kekID: file.current.kekID)
            throw error
        }
    }

    private func provision() throws -> VaultHeader {
        var h = try keyRoot.provision(salt: QSL1.bytes(16, random))
        do { h.check = try QSL1.seal(Data(), key: keyRoot.deriveKEK(header: h), aad: Self.checkAAD, random: random) } catch {
            keyRoot.destroy(kekID: h.kekID)
            throw error
        }
        return h
    }

    private func encode(_ file: VaultFile) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        do { return try encoder.encode(file) } catch { throw VaultError.io }
    }

    /// Re-reads vault.json first: if anything but this instance changed it, nothing is written.
    private func save(_ file: VaultFile, _ s: inout Inner) throws {
        let disk = try read("vault.json")
        guard disk == s.saved else { s.ring.wipe(); s.file = nil; throw VaultError.busy }
        if let disk { try put(disk, "vault.json.prev", full: true) }
        let data = try encode(file)
        try put(data, "vault.json", full: true)
        (s.saved, s.file) = (data, file)
    }

    private func put(_ data: Data, _ path: String, full: Bool = false) throws {
        let target = url(path)
        do {
            try makeDirectory(target.deletingLastPathComponent())
            try AtomicFile.write(data, to: target, fullSync: full)
        } catch { throw VaultError.io }
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
    }

    private func createExclusive(_ data: Data, _ path: String) throws -> Bool {
        let target = url(path)
        do {
            try makeDirectory(target.deletingLastPathComponent())
            return try AtomicFile.create(data, at: target, fullSync: true)
        } catch { throw VaultError.io }
    }

    private func remove(_ path: String) throws {
        let target = url(path)
        do { try FileManager.default.removeItem(at: target) } catch let e as CocoaError where e.code == .fileNoSuchFile {} catch { throw VaultError.io }
        AtomicFile.syncDirectory(target.deletingLastPathComponent())
    }

    private func makeDirectory(_ dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// A wrong KEK fails the check box (vault-wide `keyLost`); a slot that fails after that only
    /// marks its own domain damaged (`tampered`).
    private func unwrapAll(_ h: VaultHeader, _ kek: SymmetricKey) throws -> (keys: [String: [UInt16: SymmetricKey]], damaged: Set<String>) {
        guard let check = h.check else { throw VaultError.tampered }
        guard (try? QSL1.open(check, key: kek, aad: Self.checkAAD)) != nil else { throw VaultError.keyLost }
        var keys: [String: [UInt16: SymmetricKey]] = [:], damaged = Set<String>()
        for (d, list) in h.slots {
            for slot in list {
                guard var raw = try? QSL1.open(slot.wrapped, key: kek, aad: Self.slotAAD(d, slot.epoch)), raw.count == 32 else {
                    damaged.insert(d)
                    continue
                }
                keys[d, default: [:]][slot.epoch] = SymmetricKey(data: raw)
                QSL1.wipe(&raw)
            }
        }
        return (keys, damaged)
    }

    static func slotAAD(_ d: String, _ epoch: UInt16) -> Data { Data("qalm.vault/1 dk \(d) \(epoch)".utf8) }

    private func wrap(_ key: SymmetricKey, _ d: String, _ epoch: UInt16, _ kek: SymmetricKey) throws -> Data {
        var raw = bytes(key)
        defer { QSL1.wipe(&raw) }
        return try QSL1.seal(raw, key: kek, aad: Self.slotAAD(d, epoch), random: random)
    }

    /// The next epoch is above every epoch the domain ever used, shredded ones included.
    private func addSlot(_ d: String, _ s: inout Inner) throws -> (UInt16, SymmetricKey) {
        var f = s.file!
        let used = max(f.current.epochs[d] ?? 0, f.current.slots[d]?.map(\.epoch).max() ?? 0)
        guard used < .max else { throw VaultError.io }
        var raw = try QSL1.bytes(32, random)
        defer { QSL1.wipe(&raw) }
        let dk = SymmetricKey(data: raw), epoch = used + 1
        f.current.slots[d, default: []].append(KeySlot(epoch: epoch, wrapped: try wrap(dk, d, epoch, s.ring.kek!)))
        f.current.epochs[d] = epoch
        try save(f, &s)
        s.ring.domains[d, default: [:]][epoch] = dk
        return (epoch, dk)
    }

    /// `epoch == nil`: the current key for writing (created on first use).
    private func domainKey(_ d: String, _ epoch: UInt16?, _ s: inout Inner) throws -> (UInt16, SymmetricKey) {
        if s.ring.damaged.contains(d) { throw VaultError.tampered }
        guard let e = epoch ?? s.ring.domains[d]?.keys.max() else { return try addSlot(d, &s) }
        guard let k = s.ring.domains[d]?[e] else { throw VaultError.forgotten }
        return (e, k)
    }

    /// The key a file of `ref` derives from: its domain key by epoch, or its task or site key.
    /// A missing key.qsl is created only for a write, exclusively; an unreadable one is `.io`.
    private func parent(_ ref: SealedRef, _ epoch: UInt16?, _ s: inout Inner) throws -> (UInt16, SymmetricKey) {
        let domain = SealedRef.fold(ref.domain.rawValue)
        guard let dir = try ref.scopeDir else { return try domainKey(domain, epoch, &s) }
        if let k = s.ring.scoped[dir] { return (0, k) }
        let path = dir + "/key.qsl"
        if epoch == nil, try read(path) == nil {
            var raw = try QSL1.bytes(32, random)
            defer { QSL1.wipe(&raw) }
            let (e, dk) = try domainKey(domain, nil, &s), h = try newHeader(.key, .privateData, e)
            _ = try createExclusive(QSL1.sealBlob(raw, header: h, key: Self.fileKey(h, path, dk), random: random), path)
        }
        guard let data = try read(path) else { throw VaultError.forgotten }
        let h = try QSL1.Header(parsing: data)
        guard h.kind == .key else { throw VaultError.tampered }
        var raw = try QSL1.openBlob(data, header: h, key: Self.fileKey(h, path, domainKey(domain, h.epoch, &s).1))
        defer { QSL1.wipe(&raw) }
        guard raw.count == 32 else { throw VaultError.tampered }
        let key = SymmetricKey(data: raw)
        s.ring.scoped[dir] = key
        return (0, key)
    }

    private func forget(_ dir: String, _ s: inout Inner) throws {
        s.ring.scoped[dir] = nil
        try remove(dir + "/key.qsl")
    }

    private func loadLog(_ ref: SealedRef, _ path: String, _ s: inout Inner) throws {
        if try read(path) == nil {
            let epoch = try parent(ref, nil, &s).0, h = try newHeader(.record, ref.dataClass, epoch)
            _ = try createExclusive(QSL1.headerLine(h), path)
        }
        guard let data = try read(path) else { throw VaultError.io }
        let (scan, key) = try QSL1.scanRecords(data) { try Self.fileKey($0, path, parent(ref, $0.epoch, &s).1) }
        if case .tampered = scan.status { throw VaultError.tampered }
        guard scan.header.dataClass == ref.dataClass else { throw VaultError.tampered }
        if scan.intact != data { try put(scan.intact, path, full: true) }
        s.ring.logs[path] = (scan.header, key, scan.head, scan.intact.count)
    }

    private func newHeader(_ kind: QSL1.Kind, _ dc: DataClass, _ epoch: UInt16) throws -> QSL1.Header {
        QSL1.Header(kind: kind, dataClass: dc, fileID: try QSL1.bytes(16, random), keySalt: try QSL1.bytes(16, random), epoch: epoch)
    }

    /// FK = HKDF(DK or TK, salt = keySalt, info = "qalm.qsl1 <kind> <path>"), so a moved file fails.
    static func fileKey(_ h: QSL1.Header, _ path: String, _ parentKey: SymmetricKey) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: parentKey, salt: h.keySalt,
                               info: Data("qalm.qsl1 \(h.kind.rawValue) \(path)".utf8), outputByteCount: 32)
    }
}

final class VaultRecordLog: SealedRecordLog {
    let vault: Vault, ref: SealedRef
    init(vault: Vault, ref: SealedRef) { (self.vault, self.ref) = (vault, ref) }
    func append(_ record: Data) throws -> RecordReceipt { try vault.append(record, ref) }
    func readAll() throws -> RecordScan { try vault.scan(ref) }
    var head: RecordReceipt? { get throws { if let cached = try vault.cachedHead(ref) { return cached }; return try readAll().head } }
}

extension SealedRef {
    /// APFS compares names case- and normalisation-insensitively, so the vault does too.
    static func fold(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }
    static func isComponent(_ s: String) -> Bool { let f = fold(s); return !f.isEmpty && !f.hasPrefix(".") && !f.contains("/") && f != "key.qsl" }
    /// Domain-scope files live under `<domain>/_/`, so they can never meet a task or site folder.
    static let shared = "_"

    /// `tasks/<id>` or `web/sites/<name>`; nil for domain scope.
    var scopeDir: String? {
        get throws {
            let (prefix, name): (String, String)
            switch scope {
            case .domain: return nil
            case .task(let id): (prefix, name) = ("", id.rawValue)
            case .site(let site): (prefix, name) = ("sites/", site)
            }
            guard Self.isComponent(domain.rawValue), Self.isComponent(name),
                  !prefix.isEmpty || ![Self.shared, "sites"].contains(Self.fold(name)) else { throw VaultError.invalidPath }
            return Self.fold(domain.rawValue) + "/" + prefix + Self.fold(name)
        }
    }

    /// Path under the vault root; no "..", no absolute path, no hidden or reserved name.
    func path() throws -> String {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard Self.isComponent(domain.rawValue), parts.allSatisfy(Self.isComponent) else { throw VaultError.invalidPath }
        return try (scopeDir ?? Self.fold(domain.rawValue) + "/" + Self.shared) + "/" + Self.fold(relativePath)
    }
}
