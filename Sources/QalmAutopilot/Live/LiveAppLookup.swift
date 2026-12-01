import AppKit
import Foundation

/// Name-to-bundle-ID lookup for app names the model writes ("Calendar", "Preview").
enum LiveAppLookup {
    /// Names macOS shows that differ from the bundle's file name.
    static let knownNames: [String: String] = [
        "calendar": "com.apple.iCal", "reminders": "com.apple.reminders", "notes": "com.apple.Notes",
        "mail": "com.apple.mail", "safari": "com.apple.Safari", "music": "com.apple.Music",
        "spotify": "com.spotify.client", "finder": "com.apple.finder", "preview": "com.apple.Preview",
        "textedit": "com.apple.TextEdit", "terminal": "com.apple.Terminal", "messages": "com.apple.MobileSMS",
        "contacts": "com.apple.AddressBook", "system settings": "com.apple.systempreferences",
        "system preferences": "com.apple.systempreferences", "passwords": "com.apple.Passwords",
        "keychain access": "com.apple.keychainaccess", "pages": "com.apple.iWork.Pages",
        "numbers": "com.apple.iWork.Numbers", "keynote": "com.apple.iWork.Keynote", "qalm": "dev.qalm.qalm",
    ]

    static func bundleID(forName rawName: String) -> String? {
        var name = rawName.trimmingCharacters(in: .whitespaces)
        if name.lowercased().hasSuffix(".app") { name = String(name.dropLast(4)) }
        if let known = knownNames[name.lowercased()] { return known }
        for app in NSWorkspace.shared.runningApplications
        where app.localizedName?.caseInsensitiveCompare(name) == .orderedSame {
            return app.bundleIdentifier
        }
        for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                    ("~/Applications" as NSString).expandingTildeInPath] {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".app")
            if let id = Bundle(url: url)?.bundleIdentifier { return id }
        }
        return nil
    }
}
