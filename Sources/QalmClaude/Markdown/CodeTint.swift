import QalmCore

/// Chat code blocks use Core's `CodeTint` (one tinter for the app). This is only the chat's
/// fence-tag rule on top of it.
extension CodeTint {
    /// The language Core's tinter should use for a fence tag, or nil for plain text: no tag, or a
    /// tag Core does not know (chat never guesses, unlike the clipboard preview).
    static func language(for tag: String?) -> String? {
        guard let tag = tag?.trimmingCharacters(in: .whitespaces), !tag.isEmpty else { return nil }
        if tag.lowercased() == "console" { return "shell" }
        return canonicalLanguage(tag)
    }
}
