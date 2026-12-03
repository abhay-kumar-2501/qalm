import CryptoKit
import Foundation
import Synchronization
@testable import QalmCore

/// Deterministic bytes for golden fixtures and fuzzing only (never for real keys or nonces).
final class SeededRandom: Sendable {
    let seed: String
    private let counter = Mutex(0)
    init(_ seed: String) { self.seed = seed }
    var source: RandomSource {
        { [self] n in
            var out = Data()
            while out.count < n {
                let c = counter.withLock { value -> Int in value += 1; return value }
                out += Data(SHA256.hash(data: Data("\(seed) \(c)".utf8)))
            }
            return Data(out.prefix(n))
        }
    }
    func int(_ upper: Int) -> Int { Int(source(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % UInt64(max(upper, 1))) }
}

/// An in-memory Keychain that refuses to replace an item, like `KeychainStore.add`.
final class FakeSecrets: VaultSecretStore, Sendable {
    let items = Mutex<[String: String]>([:])
    let failReads = Mutex(false)
    func read(account: String) throws -> String? {
        if failReads.withLock({ $0 }) { throw KeychainError(status: errSecInteractionNotAllowed) }
        return items.withLock { $0[account] }
    }
    func add(_ value: String, account: String) throws {
        try items.withLock { items in
            guard items[account] == nil else { throw KeychainError(status: errSecDuplicateItem) }
            items[account] = value
        }
    }
    func delete(account: String) throws { _ = items.withLock { $0.removeValue(forKey: account) } }
    func accounts() throws -> [String] { items.withLock { Array($0.keys) } }
}

func payload(_ n: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }) }

func hex(_ s: String) -> Data {
    Data(stride(from: 0, to: s.count, by: 2).map { UInt8(s.dropFirst($0).prefix(2), radix: 16)! })
}

func vaultError(_ body: () throws -> Void) -> VaultError? {
    do { try body(); return nil } catch let e as VaultError { return e } catch { return nil }
}

func lines(_ d: Data) -> [Data] {
    var ls = [UInt8](d).split(separator: UInt8(10), omittingEmptySubsequences: false).map { Data($0) }
    if ls.last?.isEmpty == true { ls.removeLast() }
    return ls
}

func joined(_ ls: [Data]) -> Data { ls.reduce(Data()) { $0 + $1 + [10] } }

/// Every needle form a canary scan looks for: UTF-8, UTF-16 LE/BE and base64.
func needles(_ s: String) -> [Data] {
    [Data(s.utf8), s.data(using: .utf16LittleEndian)!, s.data(using: .utf16BigEndian)!, Data(Data(s.utf8).base64EncodedString().utf8)]
}
