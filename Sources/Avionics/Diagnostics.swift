#if DEBUG
import AppKit
import Darwin
import AvionicsCore
import SwiftUI

/// Debug-only window for the integration checks (spec section 7). It refreshes once a second
/// while open and holds nothing when closed.
@MainActor final class DiagnosticsController: HostedWindowController {
    private let env: ShellEnvironment
    private let runningFeatures: () -> Set<FeatureID>

    init(env: ShellEnvironment, runningFeatures: @escaping () -> Set<FeatureID>) {
        self.env = env
        self.runningFeatures = runningFeatures
    }

    func show() {
        let view = DiagnosticsView(env: env, runningFeatures: runningFeatures)
        present(title: "Avionics Diagnostics", content: NSHostingView(rootView: view), size: NSSize(width: 420, height: 300))
    }
}

private struct DiagnosticsView: View {
    let env: ShellEnvironment
    let runningFeatures: () -> Set<FeatureID>

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let running = runningFeatures()
            Form {
                LabeledContent("Hotkeys registered", value: "\(env.center?.registeredCount ?? 0)")
                LabeledContent("Hotkey conflicts", value: "\(env.center?.conflicts.count ?? 0)")
                LabeledContent("Metadata queries running", value: (env.context.fileSearch as? FileSearch).map { "\($0.runningQueryCount)" } ?? "n/a")
                LabeledContent("Command providers", value: (env.context.commandBar as? CommandBarController).map { "\($0.providerIDs.count)" } ?? "n/a")
                LabeledContent("Features running", value: FeatureID.allCases.filter { running.contains($0) }.map(\.rawValue).joined(separator: ", "))
                LabeledContent("Timers", value: "\(ActiveTimers.count)")
                LabeledContent("Resident memory", value: Self.residentMemory())
            }
            .formStyle(.grouped)
        }
    }

    private static func residentMemory() -> String {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return "unavailable" }
        return String(format: "%.1f MB", Double(info.resident_size) / 1_048_576)
    }
}
#endif
