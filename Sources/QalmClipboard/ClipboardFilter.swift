import Foundation
import QalmCore
import UniformTypeIdentifiers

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
    /// Every text representation counts: the primary text and each text-like extra type, so a
    /// token hidden in the HTML or RTF of a copy is caught even when the plain text is clean.
    static func looksSecret(_ content: CapturedContent) -> Bool {
        let primary: Bool
        switch content.kind {
        case .text:
            primary = SecretDetector.looksSecret(String(decoding: content.data, as: UTF8.self))
        case .richText:
            primary = SecretDetector.looksSecret(content.plain ?? "")
                || SecretDetector.looksSecret(content.preview)
                || SecretDetector.looksSecret(String(decoding: content.data, as: UTF8.self))
        case .image, .files:
            primary = false
        }
        return primary || content.extras.contains { extra in
            text(of: extra).map(SecretDetector.looksSecret) ?? false
        }
    }

    /// The text of a text-like pasteboard type (plain, HTML, RTF, XML, JSON, URL, RTFD), or nil
    /// for binary types such as images and PDF.
    static func text(of extra: PasteboardRepresentation) -> String? {
        let type = UTType(extra.type)
        let isText = type?.conforms(to: .text) == true || type?.conforms(to: .url) == true
            || type?.conforms(to: .rtfd) == true || type?.conforms(to: .flatRTFD) == true
            || extra.type == "com.apple.webarchive"
        guard isText else { return nil }
        if type?.conforms(to: .utf16PlainText) == true || type?.conforms(to: .utf16ExternalPlainText) == true {
            return String(data: extra.data, encoding: .utf16) ?? String(decoding: extra.data, as: UTF8.self)
        }
        return String(decoding: extra.data, as: UTF8.self)
    }
}
