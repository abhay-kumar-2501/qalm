import AppKit
import Foundation
import QalmCore
import Synchronization

// The seams between the tools and the system. Each is a small protocol with one live
// implementation, so every tool can be tested against a fake in a temp directory.

// MARK: Trash

/// Moves an item to the Trash and says where it went. There is no delete service: the
/// isolation script forbids `removeItem(` in every Autopilot target (10A.5).
public protocol TrashService: Sendable {
    func trash(_ url: URL) throws -> URL
    /// The Trash folder `url` would go to, so a crash between journaling and trashing can be
    /// settled by looking there (PRD 4.9). Default: nil (unknown).
    func directory(for url: URL) -> URL?
}

public extension TrashService {
    func directory(for url: URL) -> URL? { nil }
}

public struct SystemTrash: TrashService {
    public init() {}

    public func directory(for url: URL) -> URL? {
        try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: url, create: false)
    }

    public func trash(_ url: URL) throws -> URL {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return (result as URL?) ?? url
    }
}

// MARK: Processes

public struct ProcessResult: Sendable, Equatable {
    public var status: Int32
    public var standardOutput: String
    public var standardError: String

    public init(status: Int32, standardOutput: String = "", standardError: String = "") {
        self.status = status
        self.standardOutput = standardOutput
        self.standardError = standardError
    }
}

/// Runs a command-line tool (`/usr/bin/ditto`, `/usr/bin/shortcuts`). Cancelling the calling
/// task terminates the process (Stop, 10A.4).
public protocol ProcessRunning: Sendable {
    func run(_ executable: String, _ arguments: [String], standardInput: Data?) async throws -> ProcessResult
}

public struct SystemProcessRunner: ProcessRunning {
    public init() {}

    private final class Box: @unchecked Sendable {
        let process = Process()
        let out = Mutex(Data())
        let err = Mutex(Data())
    }

    public func run(_ executable: String, _ arguments: [String], standardInput: Data?) async throws -> ProcessResult {
        try Task.checkCancellation()
        let box = Box()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessResult, any Error>) in
                let process = box.process
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe
                process.standardInput = inPipe
                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if !chunk.isEmpty { box.out.withLock { $0.append(chunk) } }
                }
                errPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if !chunk.isEmpty { box.err.withLock { $0.append(chunk) } }
                }
                process.terminationHandler = { finished in
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    if let rest = try? outPipe.fileHandleForReading.readToEnd() { box.out.withLock { $0.append(rest) } }
                    if let rest = try? errPipe.fileHandleForReading.readToEnd() { box.err.withLock { $0.append(rest) } }
                    let out = String(decoding: box.out.withLock { $0 }, as: UTF8.self)
                    let err = String(decoding: box.err.withLock { $0 }, as: UTF8.self)
                    continuation.resume(returning: ProcessResult(status: finished.terminationStatus,
                                                                 standardOutput: out, standardError: err))
                }
                do {
                    try process.run()
                    if let standardInput { try? inPipe.fileHandleForWriting.write(contentsOf: standardInput) }
                    try? inPipe.fileHandleForWriting.close()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if box.process.isRunning { box.process.terminate() }
        }
    }
}

// MARK: Apple events

public struct AppleEventError: Error, Sendable, Equatable {
    public var number: Int?
    public var message: String
    public init(number: Int? = nil, message: String) {
        self.number = number
        self.message = message
    }

    /// Plain words for the model and the log; -1743 is the missing Automation permission.
    public func explained(app: String) -> String {
        switch number {
        case -1743:
            return "A background task is not allowed to control \(app). Allow it in System Settings > Privacy & Security > Automation."
        case -600, -609:
            return "\(app) is not running and could not be opened."
        case -1712:
            return "\(app) did not answer in time."
        default:
            return message
        }
    }
}

/// Sends one AppleScript to an app and returns its text result.
public protocol AppleEventRunning: Sendable {
    func run(_ script: String) async throws -> String
}

/// `NSAppleScript` on `AppleScriptLane`, the one serial queue every `NSAppleScript` in qalm runs
/// on (it is not thread safe). Compiling and running never activate the target app; a script must
/// not say `activate`. As before: cancellation is checked before the script is queued, and a
/// script that started is always waited for (bounded by the Apple-event default timeout of about
/// 120 s per event; these scripts set no `with timeout` of their own).
public final class SystemAppleEventRunner: AppleEventRunning, Sendable {
    public init() {}

    private enum Outcome: Sendable {
        case succeeded(String)
        case failed(number: Int?, message: String)
    }

    public func run(_ script: String) async throws -> String {
        try Task.checkCancellation()
        let outcome = await AppleScriptLane.perform(cancellable: false) { () -> Outcome in
            var errorInfo: NSDictionary?
            guard let compiled = NSAppleScript(source: script) else {
                return .failed(number: nil, message: "The script could not be compiled.")
            }
            let descriptor = compiled.executeAndReturnError(&errorInfo)
            if let errorInfo {
                let number = (errorInfo[NSAppleScript.errorNumber] as? NSNumber)?.intValue
                let message = (errorInfo[NSAppleScript.errorMessage] as? String) ?? "The script failed."
                return .failed(number: number, message: message)
            }
            return .succeeded(descriptor.stringValue ?? "")
        }
        switch outcome {
        case .succeeded(let text)?: return text
        case .failed(let number, let message)?: throw AppleEventError(number: number, message: message)
        case nil: throw CancellationError()   // never: not cancellable
        }
    }
}

/// Safe AppleScript text. Every value the model supplies goes through `literal`.
enum AppleScriptText {
    /// A string expression for `value`: quotes and backslashes escaped, line breaks as
    /// `linefeed` concatenations, so no input can end the literal and add script.
    static func literal(_ value: String) -> String {
        let normalised = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let pieces = normalised.split(separator: "\n", omittingEmptySubsequences: false).map { piece -> String in
            let escaped = piece.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }
        return pieces.count == 1 ? pieces[0] : "(" + pieces.joined(separator: " & linefeed & ") + ")"
    }

    /// Field and record separators in script results (ASCII unit and record separators).
    static let fieldSeparator = "\u{1F}"
    static let recordSeparator = "\u{1E}"

    /// The two separator definitions every result-building script starts with.
    static let separatorPreamble = """
    set US to character id 31
    set RS to character id 30
    """

    static func records(_ text: String) -> [[String]] {
        text.split(separator: Character(recordSeparator), omittingEmptySubsequences: true)
            .map { $0.split(separator: Character(fieldSeparator), omittingEmptySubsequences: false).map(String.init) }
    }

    /// AppleScript lines that build `variable` as a date from `date` (locale independent).
    static func dateAssignment(_ variable: String, _ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return """
        set \(variable) to current date
        set day of \(variable) to 1
        set year of \(variable) to \(c.year ?? 2000)
        set month of \(variable) to \(c.month ?? 1)
        set day of \(variable) to \(c.day ?? 1)
        set time of \(variable) to \((c.hour ?? 0) * 3600 + (c.minute ?? 0) * 60 + (c.second ?? 0))
        """
    }
}

// MARK: Workspace

public struct OpenedApp: Sendable, Equatable {
    public var name: String
    public var bundleID: String?
    public init(name: String, bundleID: String?) {
        self.name = name
        self.bundleID = bundleID
    }
}

/// Opens things without activating them (`NSWorkspace` with `activates = false`).
public protocol WorkspaceOpening: Sendable {
    func openApp(named nameOrBundleID: String) async throws -> OpenedApp
    func openDocument(_ file: URL, withAppBundleID: String?) async throws
    func openURL(_ url: URL) async throws
    func isInstalled(bundleID: String) -> Bool
    /// Whether the app with this bundle ID declares the http or https URL scheme (a web browser),
    /// or nil when no such app can be found.
    func handlesWebURLs(bundleID: String) -> Bool?
    /// Whether the app that opens `file` by default declares http or https, or nil when there is none.
    func defaultAppHandlesWebURLs(for file: URL) -> Bool?
}

public struct SystemWorkspace: WorkspaceOpening {
    public init() {}

    static var openConfiguration: NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        return configuration
    }

    static let applicationFolders = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                                     "/Applications/Utilities", NSHomeDirectory() + "/Applications"]

    /// A bundle ID, or an app name looked up in the usual application folders.
    static func applicationURL(for nameOrBundleID: String) -> URL? {
        let workspace = NSWorkspace.shared
        if nameOrBundleID.contains("."), let url = workspace.urlForApplication(withBundleIdentifier: nameOrBundleID) {
            return url
        }
        let wanted = nameOrBundleID.hasSuffix(".app") ? String(nameOrBundleID.dropLast(4)) : nameOrBundleID
        for folder in applicationFolders {
            let url = URL(fileURLWithPath: folder).appendingPathComponent(wanted + ".app")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    public func openApp(named nameOrBundleID: String) async throws -> OpenedApp {
        guard let url = Self.applicationURL(for: nameOrBundleID) else {
            throw AppleEventError(message: "No app named \(nameOrBundleID) is installed.")
        }
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: Self.openConfiguration)
        let bundle = Bundle(url: url)
        let name = (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? url.deletingPathExtension().lastPathComponent
        return OpenedApp(name: name, bundleID: bundle?.bundleIdentifier)
    }

    public func openDocument(_ file: URL, withAppBundleID bundleID: String?) async throws {
        if let bundleID {
            guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                throw AppleEventError(message: "No app with the identifier \(bundleID) is installed.")
            }
            _ = try await NSWorkspace.shared.open([file], withApplicationAt: appURL, configuration: Self.openConfiguration)
        } else {
            _ = try await NSWorkspace.shared.open(file, configuration: Self.openConfiguration)
        }
    }

    public func openURL(_ url: URL) async throws {
        _ = try await NSWorkspace.shared.open(url, configuration: Self.openConfiguration)
    }

    public func isInstalled(bundleID: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    /// Per bundle ID, whether the app declares a web scheme (its Info.plist is read once).
    private static let webSchemeCache = Mutex<[String: Bool]>([:])

    public func handlesWebURLs(bundleID: String) -> Bool? {
        let key = bundleID.lowercased()
        if let cached = Self.webSchemeCache.withLock({ $0[key] }) { return cached }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let result = Self.declaresWebScheme(at: app)
        Self.webSchemeCache.withLock { $0[key] = result }
        return result
    }

    public func defaultAppHandlesWebURLs(for file: URL) -> Bool? {
        NSWorkspace.shared.urlForApplication(toOpen: file).map(Self.declaresWebScheme(at:))
    }

    /// Reads only the app's Info.plist; an unreadable one counts as a browser (fail closed).
    static func declaresWebScheme(at app: URL) -> Bool {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return true }
        return declaresWebScheme(info)
    }

    /// True when `CFBundleURLTypes` lists the http or https scheme.
    static func declaresWebScheme(_ info: [String: Any]) -> Bool {
        let types = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
        return types.contains { entry in
            (entry["CFBundleURLSchemes"] as? [String] ?? []).contains { ["http", "https"].contains($0.lowercased()) }
        }
    }
}
