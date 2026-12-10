import Foundation
import Observation
import QalmCore
import Synchronization

// Network quality test (spec 10.6): `/usr/bin/networkQuality -c`, parsed. User-initiated only,
// asks first on an expensive or constrained path, and Cancel kills the process.

public struct NetworkQualityResult: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let date: Date
    public let downloadMbps: Double
    public let uploadMbps: Double
    /// Round-trips per minute under load; higher is better.
    public let responsivenessRPM: Double?
    /// Idle latency in milliseconds.
    public let baseRTTMilliseconds: Double?
    public let interfaceName: String?

    public init(id: UUID = UUID(), date: Date, downloadMbps: Double, uploadMbps: Double,
                responsivenessRPM: Double? = nil, baseRTTMilliseconds: Double? = nil, interfaceName: String? = nil) {
        self.id = id
        self.date = date
        self.downloadMbps = downloadMbps
        self.uploadMbps = uploadMbps
        self.responsivenessRPM = responsivenessRPM
        self.baseRTTMilliseconds = baseRTTMilliseconds
        self.interfaceName = interfaceName
    }

    /// Apple's own bands: under 200 RPM is low, up to 1000 medium, above that high.
    public var responsivenessGrade: String? {
        guard let rpm = responsivenessRPM else { return nil }
        return rpm >= 1000 ? "High" : rpm >= 200 ? "Medium" : "Low"
    }
}

public enum NetworkQualityError: Error, Equatable, Sendable, LocalizedError {
    case malformed
    case reported(String)
    case failed(status: Int32, message: String)

    public var errorDescription: String? {
        switch self {
        case .malformed: "The network test returned something qalm could not read."
        case .reported(let message): "The network test reported an error: \(message)"
        case .failed(_, let message): message.isEmpty ? "The network test stopped early." : message
        }
    }
}

public enum NetworkQualityParser {
    /// Reads the JSON `networkQuality -c` prints: throughputs in bit/s, responsiveness in RPM,
    /// `base_rtt` in milliseconds.
    public static func parse(_ data: Data, date: Date = Date()) throws -> NetworkQualityResult {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NetworkQualityError.malformed
        }
        func number(_ key: String) -> Double? { (object[key] as? NSNumber)?.doubleValue }
        if let code = number("error_code"), code != 0 {
            throw NetworkQualityError.reported((object["error_domain"] as? String) ?? "code \(Int(code))")
        }
        guard let down = number("dl_throughput"), let up = number("ul_throughput"), down.isFinite, up.isFinite else {
            throw NetworkQualityError.malformed
        }
        return NetworkQualityResult(
            date: date, downloadMbps: down / 1_000_000, uploadMbps: up / 1_000_000,
            responsivenessRPM: number("responsiveness"), baseRTTMilliseconds: number("base_rtt"),
            interfaceName: object["interface_name"] as? String)
    }
}

// MARK: - Process seam

public struct ProcessOutput: Sendable, Equatable {
    public var status: Int32
    public var standardOutput: Data
    public var standardError: Data

    public init(status: Int32, standardOutput: Data, standardError: Data = Data()) {
        self.status = status
        self.standardOutput = standardOutput
        self.standardError = standardError
    }
}

/// Runs one command to completion. Cancelling the calling task terminates the process.
public protocol ProcessRunning: Sendable {
    func run(executable: String, arguments: [String]) async throws -> ProcessOutput
}

/// `Foundation.Process`, with output collected as it arrives and termination on task cancellation.
public struct SystemProcessRunner: ProcessRunning {
    public init() {}

    private final class Box: @unchecked Sendable {
        let process = Process()
        let out = Mutex(Data())
        let err = Mutex(Data())
    }

    public func run(executable: String, arguments: [String]) async throws -> ProcessOutput {
        let box = Box()
        box.process.executableURL = URL(fileURLWithPath: executable)
        box.process.arguments = arguments
        let outPipe = Pipe(), errPipe = Pipe()
        box.process.standardOutput = outPipe
        box.process.standardError = errPipe
        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty { box.out.withLock { $0.append(chunk) } }
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty { box.err.withLock { $0.append(chunk) } }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessOutput, any Error>) in
                box.process.terminationHandler = { process in
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    let tailOut = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let tailErr = errPipe.fileHandleForReading.readDataToEndOfFile()
                    let out = box.out.withLock { data -> Data in data.append(tailOut); return data }
                    let err = box.err.withLock { data -> Data in data.append(tailErr); return data }
                    continuation.resume(returning: ProcessOutput(status: process.terminationStatus,
                                                                 standardOutput: out, standardError: err))
                }
                do {
                    try box.process.run()
                } catch {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if box.process.isRunning { box.process.terminate() }
        }
    }
}

// MARK: - Model

/// State of the network test card.
public enum NetworkTestState: Equatable, Sendable {
    case idle
    case running
    case failed(String)
    case cancelled
}

/// Runs the test and keeps the last ten results in memory (telemetry history is memory-only, 11.4).
@MainActor @Observable public final class NetworkTestModel {
    public static let historyLimit = 10
    public static let executable = "/usr/bin/networkQuality"
    public static let arguments = ["-c"]
    public static let activityID = "telemetry.networkTest"
    public static let noticeID = "telemetry.networkTest.notice"
    /// The leaf the test produces (spec 0A), recorded in the hub after each run.
    public static let metricID: MetricID = "network.quality"

    /// `[download Mbit/s, upload Mbit/s, responsiveness RPM, base RTT ms]`; a missing value ends
    /// the list there, so every element keeps its position.
    static func metricValue(_ result: NetworkQualityResult) -> [Double] {
        var values = [result.downloadMbps, result.uploadMbps]
        if let rpm = result.responsivenessRPM {
            values.append(rpm)
            if let rtt = result.baseRTTMilliseconds { values.append(rtt) }
        }
        return values
    }

    public private(set) var state: NetworkTestState = .idle
    public private(set) var results: [NetworkQualityResult] = []
    public var latest: NetworkQualityResult? { results.first }

    @ObservationIgnored private let runner: any ProcessRunning
    @ObservationIgnored private let hub: @MainActor () -> any SensorHubProviding
    @ObservationIgnored private let confirm: any ConfirmationPresenting
    @ObservationIgnored private let activities: any ActivityPosting
    @ObservationIgnored private let notices: (any NoticePresenting)?
    @ObservationIgnored private let isObserved: @MainActor () -> Bool
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var cancelRequested = false

    public init(runner: any ProcessRunning = SystemProcessRunner(),
                hub: @escaping @MainActor () -> any SensorHubProviding,
                confirm: any ConfirmationPresenting, activities: any ActivityPosting,
                notices: (any NoticePresenting)? = nil, isObserved: (@MainActor () -> Bool)? = nil,
                now: @escaping @MainActor () -> Date = { Date() }) {
        self.runner = runner
        self.hub = hub
        self.confirm = confirm
        self.activities = activities
        self.notices = notices
        // With nobody watching the activity bus (the Island is off) the result would show nowhere,
        // so it goes out as a notice instead.
        self.isObserved = isObserved ?? { [weak center = activities as? ActivityCenter] in
            (center?.observerCount ?? 0) > 0
        }
        self.now = now
    }

    public var isRunning: Bool { state == .running }

    /// What the path is: nil when it is ordinary, otherwise the words for the warning.
    public func meteredReason() -> String? {
        let hub = hub()
        let expensive = hub.latest("network.isExpensive").map { MetricPresentation.isTruthy($0.value) } ?? false
        let constrained = hub.latest("network.isConstrained").map { MetricPresentation.isTruthy($0.value) } ?? false
        switch (expensive, constrained) {
        case (true, true): return "a metered connection in Low Data Mode"
        case (true, false): return "a metered connection (a hotspot, for example)"
        case (false, true): return "a connection in Low Data Mode"
        case (false, false): return nil
        }
    }

    /// Starts one run, after asking when the path is metered. Returns when the run has finished
    /// (or was declined, cancelled or failed). A second call while running does nothing.
    public func start() async {
        guard !isRunning else { return }
        if let reason = meteredReason() {
            let ok = await confirm.confirm(ConfirmationRequest(
                title: "Run the network test?",
                message: "You are on \(reason). The test downloads and uploads data for about 15 seconds and can use several hundred megabytes.",
                detail: nil, confirmTitle: "Run Test", style: .outward))
            guard ok else { return }
        }
        guard !isRunning else { return }
        state = .running
        cancelRequested = false
        postProgress()
        let runner = runner
        let work = Task { () -> Result<NetworkQualityResult, any Error> in
            do {
                let output = try await runner.run(executable: Self.executable, arguments: Self.arguments)
                try Task.checkCancellation()
                guard output.status == 0 else {
                    let message = String(decoding: output.standardError, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    throw NetworkQualityError.failed(status: output.status, message: message)
                }
                return .success(try NetworkQualityParser.parse(output.standardOutput))
            } catch {
                return .failure(error)
            }
        }
        task = Task { @MainActor [weak self] in
            let outcome = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            self?.finish(outcome)
        }
        await task?.value
    }

    /// Cancel kills the process (spec 10.6).
    public func cancel() {
        guard isRunning else { return }
        cancelRequested = true
        task?.cancel()
    }

    func finish(_ outcome: Result<NetworkQualityResult, any Error>) {
        task = nil
        activities.end(id: Self.activityID)
        switch outcome {
        case .success(let result) where !cancelRequested:
            let stamped = NetworkQualityResult(
                date: now(), downloadMbps: result.downloadMbps, uploadMbps: result.uploadMbps,
                responsivenessRPM: result.responsivenessRPM, baseRTTMilliseconds: result.baseRTTMilliseconds,
                interfaceName: result.interfaceName)
            results.insert(stamped, at: 0)
            if results.count > Self.historyLimit { results.removeLast(results.count - Self.historyLimit) }
            state = .idle
            // Hand the result to the hub (spec 0A: the test produces `network.quality`), so the
            // drill-down, export, automations and read_telemetry see the latest run too.
            hub().record([MetricReading(id: Self.metricID, value: .vector(Self.metricValue(stamped)), date: stamped.date)])
            postResult(stamped)
            if !isObserved() {
                notices?.show(Notice(
                    id: Self.noticeID, title: "Network test done",
                    message: "Download \(TelemetryFormat.value(stamped.downloadMbps, unit: .megabitsPerSecond, fractionDigits: 0)), "
                        + "upload \(TelemetryFormat.value(stamped.uploadMbps, unit: .megabitsPerSecond, fractionDigits: 0)).",
                    symbol: "speedometer"))
            }
        case .success:
            state = .cancelled
        case .failure(let error):
            if cancelRequested || error is CancellationError {
                state = .cancelled
            } else {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                state = .failed(message)
                if !isObserved() {
                    notices?.show(Notice(id: Self.noticeID, title: "Network test failed", message: message,
                                         symbol: "exclamationmark.triangle"))
                }
            }
        }
    }

    private func postProgress() {
        activities.post(Activity(
            id: Self.activityID, kind: .network, lifetime: .ongoing, urgency: .normal,
            glyph: ActivityGlyph(symbol: "speedometer", tint: .accent), readout: .text("TESTING"),
            title: "Network test", subtitle: "About 15 seconds", rows: [],
            actions: [ActivityAction(id: "cancel", title: "Cancel", symbol: "xmark") { [weak self] in self?.cancel() }]))
    }

    private func postResult(_ result: NetworkQualityResult) {
        activities.post(Activity(
            id: Self.activityID + ".result", kind: .network, lifetime: .transient(seconds: 8), urgency: .normal,
            glyph: ActivityGlyph(symbol: "speedometer", tint: .normal),
            readout: .text("↓\(Int(result.downloadMbps.rounded()))M"), title: "Network test done",
            subtitle: nil,
            rows: [("Download", TelemetryFormat.value(result.downloadMbps, unit: .megabitsPerSecond, fractionDigits: 0)),
                   ("Upload", TelemetryFormat.value(result.uploadMbps, unit: .megabitsPerSecond, fractionDigits: 0))],
            actions: []))
    }
}
