import Foundation
import os

/// Thin `os.Logger` wrapper, subsystem `dev.avionics.Avionics`.
///
/// Messages are logged as public so they are readable in Console. Never pass clipboard
/// contents, selected text, prompts, model output or API keys to it.
public struct Log: Sendable {
    public static let subsystem = "dev.avionics.Avionics"

    public init() {}

    public func info(_ message: String, category: String) {
        Logger(subsystem: Self.subsystem, category: category).info("\(message, privacy: .public)")
    }

    public func error(_ message: String, category: String) {
        Logger(subsystem: Self.subsystem, category: category).error("\(message, privacy: .public)")
    }
}
