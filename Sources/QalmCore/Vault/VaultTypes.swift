import Foundation

public enum DataClass: UInt8, Sendable, Codable { case publicData = 0, config = 1, privateData = 2 }

/// No payloads: descriptions never carry plaintext, paths or key bytes. `keyLost` is vault-wide
/// (the KEK cannot be derived); `forgotten` is one deleted task, site, domain or epoch key.
public enum VaultError: Error, Equatable, Sendable {
    case locked, busy, missing, forgotten, tampered, schema, newerFormat, keyLost, invalidPath, io
}

/// What the user can do about a vault state; the UI maps each to one button.
public enum RecoveryAction: Sendable, Equatable { case none, unlockMac, retry, updateApp, startFresh }

extension VaultError {
    /// Plain-language text for people; never a path, plaintext or key material.
    public var userFacing: (message: String, action: RecoveryAction) {
        switch self {
        case .locked: ("Unlock your Mac to open qalm's saved data.", .unlockMac)
        case .busy: ("Another copy of qalm is using this data. Quit it and try again.", .retry)
        case .missing: ("This item hasn't been saved yet.", .none)
        case .forgotten: ("This item was deleted and can't be opened.", .none)
        case .tampered: ("Some saved data was changed outside qalm, so qalm didn't use it.", .none)
        case .schema: ("This item was saved in a form this version of qalm can't read.", .none)
        case .newerFormat: ("This data was saved by a newer qalm. Update qalm to open it.", .updateApp)
        case .keyLost: ("qalm's saved data can't be opened on this Mac.", .startFresh)
        case .invalidPath: ("qalm couldn't save this item.", .none)
        case .io: ("qalm couldn't reach its saved data. Try again.", .retry)
        }
    }
}

public struct RecordReceipt: Sendable, Equatable { public let seq: UInt64, tag: Data }

public struct RecordScan: Sendable, Equatable {
    public enum Status: Sendable, Equatable { case intact, tornTail(dropped: Int), tampered(atSeq: UInt64) }
    public let records: [Data], status: Status, head: RecordReceipt?
}
