import AppKit
import QalmCore

/// Decides whether a pasteboard change must not be recorded.
enum ClipboardFilter {
    /// Types that mark content as secret, transient or machine-made. The shared set, so the
    /// history and `read_clipboard` refuse exactly the same items.
    static var blockedTypes: Set<String> { PasteboardPrivacy.blockedTypes }

    /// Password managers and Keychain Access. Always excluded, whatever the user's own list says;
    /// the Settings list holds only the user's additions. Browser-extension password managers
    /// run inside the browser, so they are covered by the concealed type they set (and by
    /// `SecretDetector` for tokens), not by bundle ID.
    static let defaultExcludedBundleIDs: [String] = [
        "com.apple.Passwords",
        "com.apple.keychainaccess",
        "com.1password.1password",          // 1Password 8
        "com.1password.safari",             // 1Password for Safari
        "com.agilebits.onepassword7",
        "com.agilebits.onepassword-osx",    // 1Password 6
        "com.agilebits.onepassword4",
        "com.bitwarden.desktop",
        "com.bitwarden.desktop.safari",
        "com.8bit.bitwarden",
        "org.keepassxc.keepassxc",
        "com.dashlane.Dashlane",
        "com.dashlane.dashlanephonefinal",
        "in.sinew.Enpass-Desktop",
        "in.sinew.Walletx",
        "com.hicknhacksoftware.MacPass",
        "com.markmcguill.strongbox.mac.pro",
        "me.proton.pass.electron",
    ]

    static func declaresBlockedType(_ types: [String]) -> Bool {
        PasteboardPrivacy.declaresBlockedType(types)
    }

    /// True for a built-in password manager or an app on the user's list.
    static func isExcluded(bundleID: String?, excluded: [String]) -> Bool {
        guard let bundleID else { return false }
        return defaultExcludedBundleIDs.contains(bundleID) || excluded.contains(bundleID)
    }

    /// Built-ins first, then the user's additions, without duplicates.
    static func allExcluded(user: [String]) -> [String] {
        defaultExcludedBundleIDs + user.filter { !defaultExcludedBundleIDs.contains($0) }
    }

    /// Text that must not go into the history: it looks like a credential. The item is skipped
    /// outright (no blob, no preview, no index entry), which is safer than a redacted copy.
    /// Every text representation counts: the primary text, the text of an RTF primary, and the
    /// raw bytes of every extra type (whatever its type says), each scanned to the end.
    static func looksSecret(_ content: CapturedContent) -> Bool {
        let primary: Bool
        switch content.kind {
        case .text:
            primary = bytesLookSecret(content.data)
        case .richText:
            // The raw RTF always: a token can sit where parsing hides it (a HYPERLINK field's
            // URL, hidden \v text). The parsed text too, for tokens split by RTF escapes.
            primary = bytesLookSecret(content.data)
                || bytesLookSecret(Data((content.plain ?? "").utf8))
                || SecretDetector.looksSecret(content.preview)
                || bytesLookSecret(Data((NSAttributedString(rtf: content.data, documentAttributes: nil)?.string ?? "").utf8))
        case .image, .files:
            primary = false
        }
        return primary || content.extras.contains(where: extraLooksSecret)
    }

    /// Fail closed: the bytes are read as UTF-8 whatever the declared type, and again as UTF-16
    /// when they carry a byte-order mark or look NUL-interleaved (UTF-16 HTML).
    static func extraLooksSecret(_ extra: PasteboardRepresentation) -> Bool {
        if bytesLookSecret(extra.data) { return true }
        if let utf16 = utf16Text(extra.data) { return bytesLookSecret(Data(utf16.utf8)) }
        return false
    }

    /// Bytes per window. A lossy UTF-8 decode can triple the size (each bad byte becomes U+FFFD),
    /// so a window never exceeds `SecretDetector.scanLimit` once decoded and nothing is cut off.
    static let scanWindow = SecretDetector.scanLimit / 3
    /// Windows overlap by more than the longest token pattern, so none is split unseen.
    static let scanOverlap = 4096

    /// `SecretDetector` over all of `data`, in overlapping windows (the detector itself stops at
    /// `scanLimit`).
    static func bytesLookSecret(_ data: Data) -> Bool {
        var start = data.startIndex
        while start < data.endIndex {
            let end = min(start + scanWindow, data.endIndex)
            if SecretDetector.looksSecret(String(decoding: data[start..<end], as: UTF8.self)) { return true }
            if end == data.endIndex { break }
            start = end - scanOverlap
        }
        return false
    }

    /// The bytes as UTF-16 text when they look like it: a byte-order mark, or a zero in most
    /// high bytes of the first characters. Nil otherwise.
    static func utf16Text(_ data: Data) -> String? {
        guard data.count >= 4 else { return nil }
        let bytes = [UInt8](data.prefix(512))
        if (bytes[0] == 0xFF && bytes[1] == 0xFE) || (bytes[0] == 0xFE && bytes[1] == 0xFF) {
            return String(data: data, encoding: .utf16) ?? lossyUTF16(data, littleEndian: bytes[0] == 0xFF)
        }
        let pairs = bytes.count / 2
        var evenZeros = 0, oddZeros = 0
        for i in 0..<pairs {
            if bytes[2 * i] == 0 { evenZeros += 1 }
            if bytes[2 * i + 1] == 0 { oddZeros += 1 }
        }
        if oddZeros * 10 >= pairs * 6 {
            return String(data: data, encoding: .utf16LittleEndian) ?? lossyUTF16(data, littleEndian: true)
        }
        if evenZeros * 10 >= pairs * 6 {
            return String(data: data, encoding: .utf16BigEndian) ?? lossyUTF16(data, littleEndian: false)
        }
        return nil
    }

    /// UTF-16 with bad sequences replaced, so malformed text is still scanned (fail closed).
    static func lossyUTF16(_ data: Data, littleEndian: Bool) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(data.count / 2)
        var index = data.startIndex
        while index + 1 < data.endIndex {
            let a = UInt16(data[index]), b = UInt16(data[index + 1])
            units.append(littleEndian ? a | b << 8 : a << 8 | b)
            index += 2
        }
        return String(decoding: units, as: UTF16.self)
    }
}
