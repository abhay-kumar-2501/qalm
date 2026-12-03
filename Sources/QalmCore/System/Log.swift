import Foundation
import os

/// A log message whose interpolated values are private unless marked public.
///
/// `os.Logger` needs a compile-time format string, so a message built at run time would be
/// redacted as a whole. This type keeps the literal text of the message (static source text,
/// never user data) separate from the interpolated values:
///
/// - `"Could not read \(error.localizedDescription)"` logs the text with `<private>` in place of
///   the value, and the value itself as a private argument (redacted in Console unless unmasked).
/// - `"Probe \(public: id) overran \(public: count) times"` marks values that can never be user
///   data (counts, enum states, durations, fixed identifiers) as public.
///
/// Never mark clipboard contents, selected text, prompts, model output, paths, titles, app names,
/// error descriptions or API keys public.
public struct LogMessage: ExpressibleByStringInterpolation, Sendable, Equatable {
    /// The message with every private value replaced by `<private>`. Safe to log publicly.
    public private(set) var publicText = ""
    /// The private values in order of appearance.
    public private(set) var privateValues: [String] = []

    public init(stringLiteral value: String) { publicText = value }

    public init(stringInterpolation: Interpolation) {
        publicText = stringInterpolation.publicText
        privateValues = stringInterpolation.privateValues
    }

    public struct Interpolation: StringInterpolationProtocol {
        var publicText = ""
        var privateValues: [String] = []

        public init(literalCapacity: Int, interpolationCount: Int) {
            publicText.reserveCapacity(literalCapacity + interpolationCount * 10)
        }

        public mutating func appendLiteral(_ literal: String) { publicText += literal }

        /// Default: the value is private.
        public mutating func appendInterpolation<T>(_ value: T) {
            publicText += "<private>"
            privateValues.append(String(describing: value))
        }

        /// Only for values that can never contain user data: counts, enum states, durations,
        /// fixed identifiers.
        public mutating func appendInterpolation<T>(public value: T) {
            publicText += String(describing: value)
        }
    }
}

/// Thin `os.Logger` wrapper, subsystem `dev.qalm.qalm`.
///
/// Interpolated values are private by default (see `LogMessage`); the static text stays readable
/// in Console. Never pass clipboard contents, selected text, prompts, model output or API keys
/// to it, even as private values.
public struct Log: Sendable {
    public static let subsystem = "dev.qalm.qalm"

    public init() {}

    public func info(_ message: LogMessage, category: String) {
        let logger = Logger(subsystem: Self.subsystem, category: category)
        if message.privateValues.isEmpty {
            logger.info("\(message.publicText, privacy: .public)")
        } else {
            logger.info("\(message.publicText, privacy: .public) [\(message.privateValues.joined(separator: " | "), privacy: .private)]")
        }
    }

    public func error(_ message: LogMessage, category: String) {
        let logger = Logger(subsystem: Self.subsystem, category: category)
        if message.privateValues.isEmpty {
            logger.error("\(message.publicText, privacy: .public)")
        } else {
            logger.error("\(message.publicText, privacy: .public) [\(message.privateValues.joined(separator: " | "), privacy: .private)]")
        }
    }
}
