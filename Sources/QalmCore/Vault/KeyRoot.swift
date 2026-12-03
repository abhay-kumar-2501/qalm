import CryptoKit
import Foundation

/// One key set in `vault.json`: root material for the KEK and the domain keys it wraps.
public struct VaultHeader: Codable, Sendable, Equatable {
    public var root: String, kekID: String, salt: Data
    public var seBlob: Data?, staticPublic: Data?
    /// An empty AES-GCM box under the KEK, so a wrong KEK is told apart from a damaged slot.
    public var check: Data?
    public var slots: [String: [KeySlot]] = [:]
    /// Highest epoch ever used per domain, so a shredded domain never reuses one.
    public var epochs: [String: UInt16] = [:]

    public init(root: String, kekID: String, salt: Data, seBlob: Data? = nil, staticPublic: Data? = nil) {
        (self.root, self.kekID, self.salt, self.seBlob, self.staticPublic) = (root, kekID, salt, seBlob, staticPublic)
    }
}

public struct KeySlot: Codable, Sendable, Equatable { public var epoch: UInt16, wrapped: Data }

/// Where the KEK comes from: `SecureEnclaveKeyRoot` in the app, an in-memory root in tests.
public protocol KeyRoot: Sendable {
    /// New root material under a fresh `kekID`; never overwrites an existing secret.
    func provision(salt: Data) throws -> VaultHeader
    /// Throws `VaultError.keyLost` when the material is gone or does not match this Mac.
    func deriveKEK(header: VaultHeader) throws -> SymmetricKey
    func destroy(kekID: String)
    /// Destroys every secret this root ever made, readable vault.json or not (panic wipe).
    func destroyAll() throws
}

/// The Keychain operations the vault needs; `KeychainStore` in the app.
public protocol VaultSecretStore: Sendable {
    func read(account: String) throws -> String?
    func add(_ value: String, account: String) throws
    func delete(account: String) throws
    func accounts() throws -> [String]
}

extension KeychainStore: VaultSecretStore {}

/// KEK = HKDF-SHA256(ikm, salt = vaultSalt, info = "qalm.vault/1 kek").
public func vaultKEK(ikm: Data, salt: Data) -> SymmetricKey {
    HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt,
                           info: Data("qalm.vault/1 kek".utf8), outputByteCount: 32)
}

/// ikm = ECDH(K_dev, P_static) ‖ S_kc. Without a Secure Enclave (VM, CI) K_dev's part is 32 random
/// bytes in a second Keychain item and the root is recorded as `keychain-only`.
public struct SecureEnclaveKeyRoot: KeyRoot {
    let secrets: any VaultSecretStore
    let useEnclave: Bool

    public init(secrets: any VaultSecretStore = KeychainStore(thisDeviceOnly: true), useEnclave: Bool = SecureEnclave.isAvailable) {
        (self.secrets, self.useEnclave) = (secrets, useEnclave)
    }

    public func provision(salt: Data) throws -> VaultHeader {
        let id = try QSL1.bytes(8, QSL1.systemRandom).map { String(format: "%02x", $0) }.joined()
        do {
            try put("vault-secret-\(id)")
            guard useEnclave else {
                try put("vault-device-\(id)")
                return VaultHeader(root: "keychain-only", kekID: id, salt: salt)
            }
            let device = try SecureEnclave.P256.KeyAgreement.PrivateKey()
            return VaultHeader(root: "secure-enclave", kekID: id, salt: salt, seBlob: device.dataRepresentation,
                               staticPublic: P256.KeyAgreement.PrivateKey().publicKey.rawRepresentation)
        } catch {
            destroy(kekID: id)
            throw error as? VaultError ?? .io
        }
    }

    public func deriveKEK(header h: VaultHeader) throws -> SymmetricKey {
        var device: Data
        switch h.root {
        case "keychain-only": device = try get("vault-device-\(h.kekID)")
        case "secure-enclave" where useEnclave:
            guard let blob = h.seBlob, let pub = h.staticPublic,
                  let key = try? SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob),
                  let p = try? P256.KeyAgreement.PublicKey(rawRepresentation: pub),
                  let shared = try? key.sharedSecretFromKeyAgreement(with: p) else { throw VaultError.keyLost }
            device = shared.withUnsafeBytes { Data($0) }
        default: throw VaultError.keyLost
        }
        var secret = try get("vault-secret-\(h.kekID)"), ikm = device + secret
        defer { QSL1.wipe(&device); QSL1.wipe(&secret); QSL1.wipe(&ikm) }
        return vaultKEK(ikm: ikm, salt: h.salt)
    }

    public func destroy(kekID: String) {
        for account in ["vault-secret-\(kekID)", "vault-device-\(kekID)"] { try? secrets.delete(account: account) }
    }

    public func destroyAll() throws {
        do { for a in try secrets.accounts() where a.hasPrefix("vault-") { try secrets.delete(account: a) } } catch { throw VaultError.io }
    }

    private func get(_ account: String) throws -> Data {
        let value: String?
        do { value = try secrets.read(account: account) } catch { throw VaultError.io }
        guard let value, let data = Data(base64Encoded: value), data.count == 32 else { throw VaultError.keyLost }
        return data
    }

    private func put(_ account: String) throws {
        var bytes = try QSL1.bytes(32, QSL1.systemRandom)
        defer { QSL1.wipe(&bytes) }
        do { try secrets.add(bytes.base64EncodedString(), account: account) } catch { throw VaultError.io }
    }
}
