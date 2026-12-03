# S2 platform checks (2026-12-02, macOS 26.5.2 25F84)

Ad-hoc `swiftc` binary, no entitlements, run from a scratch folder (not in the repo):

- `SecItemAdd` generic password, service `qalm.s2-probe`, `kSecUseDataProtectionKeychain: true`: **-34018** (errSecMissingEntitlement); nothing was created.
- `SecItemCopyMatching` of that item: **-25300** (errSecItemNotFound). `SecItemDelete`: **-34018**; a read after it: -25300.
- `SecureEnclave.isAvailable`: **true**.
- `FileProtectionType.complete` via `setAttributes`: accepted, reads back `NSFileProtectionComplete` (enforcement while locked unverified).

The data protection keychain needs an entitlement this build cannot have, so the vault keeps the file-based login keychain (`KeychainStore(thisDeviceOnly: true)`).
