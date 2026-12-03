import CryptoKit
import Foundation
import Synchronization
@testable import QalmCore

/// In-memory key root: the "Keychain" is a set of present secret ids, the "SE blob" a hash of the
/// seed, so a different seed is a different Mac. Counts derivations for the zero-idle test.
final class TestKeyRoot: KeyRoot, Sendable {
    let seed: String
    private let state: Mutex<(secrets: Set<String>, derivations: Int, next: Int)>

    init(seed: String = "seed-a", secrets: Set<String> = []) {
        self.seed = seed
        state = Mutex((secrets, 0, 0))
    }

    var derivations: Int { state.withLock { $0.derivations } }
    var secrets: Set<String> { state.withLock { $0.secrets } }
    func forget(_ kekID: String) { _ = state.withLock { $0.secrets.remove(kekID) } }
    func blob(_ kekID: String) -> Data { Data(SHA256.hash(data: Data("blob \(seed) \(kekID)".utf8))) }
    func kek(_ h: VaultHeader) -> SymmetricKey { vaultKEK(ikm: Data("\(seed) \(h.kekID)".utf8), salt: h.salt) }

    func provision(salt: Data) throws -> VaultHeader {
        let id = state.withLock { s -> String in s.next += 1; let id = "\(seed)-\(s.next)"; s.secrets.insert(id); return id }
        return VaultHeader(root: "test", kekID: id, salt: salt, seBlob: blob(id))
    }

    func deriveKEK(header h: VaultHeader) throws -> SymmetricKey {
        let present = state.withLock { s -> Bool in s.derivations += 1; return s.secrets.contains(h.kekID) }
        guard h.root == "test", present, h.seBlob == blob(h.kekID) else { throw VaultError.keyLost }
        return kek(h)
    }

    func destroy(kekID: String) { forget(kekID) }
    func destroyAll() throws { state.withLock { $0.secrets = [] } }
}

struct ProbeKill: Error {}

struct VaultBox {
    let root = makeTempDirectory().appendingPathComponent("vault")
    let keys: TestKeyRoot
    init(keys: TestKeyRoot = TestKeyRoot()) { self.keys = keys }

    /// A fresh instance (a relaunch). Callers keep at most one alive at a time: a second live
    /// instance on the same root is refused with `.busy`.
    func vault(killAt point: String? = nil, random: RandomSource? = nil) -> Vault {
        Vault(root: root, keyRoot: keys, random: random ?? QSL1.systemRandom, probe: { if $0 == point { throw ProbeKill() } })
    }

    func fileURL(_ ref: SealedRef) throws -> URL { root.appendingPathComponent(try ref.path()) }
    func bytes(_ ref: SealedRef) throws -> Data { try Data(contentsOf: fileURL(ref)) }
    func replace(_ ref: SealedRef, _ data: Data) throws { try data.write(to: fileURL(ref)) }
    var vaultURL: URL { root.appendingPathComponent("vault.json") }

    var vaultJSON: [String: Any] {
        get throws { try JSONSerialization.jsonObject(with: Data(contentsOf: vaultURL)) as! [String: Any] }
    }

    var current: [String: Any] { get throws { try vaultJSON["current"] as! [String: Any] } }

    func editCurrent(_ edit: (inout [String: Any]) -> Void) throws {
        var json = try vaultJSON, current = json["current"] as! [String: Any]
        edit(&current)
        json["current"] = current
        try JSONSerialization.data(withJSONObject: json).write(to: vaultURL)
    }

    func chmod(_ url: URL, _ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
}
