import AppKit
import Observation
import os
import ServiceManagement
import SwiftUI

/// Launch at login through `SMAppService.mainApp`.
@MainActor @Observable public final class LoginItemModel {
    public private(set) var status: SMAppService.Status
    public var error: String?
    @ObservationIgnored private var activeToken: ObservationToken?

    public init() {
        status = SMAppService.mainApp.status
        // An approval given in System Settings shows up when the user comes back; no polling.
        activeToken = NotificationObserving.onMain(NSApplication.didBecomeActiveNotification) { [weak self] in
            self?.refresh()
        }
    }

    /// Shown when macOS refuses the change. The cause from macOS goes to the log, not the user.
    public static let changeFailedMessage = "qalm couldn't change this setting. Try again in System Settings > General > Login Items."
    private static let log = Logger(subsystem: "dev.qalm.qalm", category: "login-item")

    public var isOn: Bool { status == .enabled || status == .requiresApproval }

    public func refresh() { status = SMAppService.mainApp.status }

    /// "Remove All qalm Data": qalm must not start again at login once its data is gone.
    /// Returns false when macOS refused.
    public static func unregisterForRemoval() -> Bool {
        do { try SMAppService.mainApp.unregister(); return true } catch { return SMAppService.mainApp.status == .notRegistered || SMAppService.mainApp.status == .notFound }
    }

    public func setEnabled(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            Self.log.error("Login item change failed: \(error.localizedDescription, privacy: .public)")
            self.error = Self.changeFailedMessage
        }
        refresh()
    }
}

public struct LoginItemToggle: View {
    /// Only opens System Settings, so no ellipsis.
    public static let openSettingsTitle = "Open Login Items"
    @Bindable var model: LoginItemModel

    public init(model: LoginItemModel) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Open qalm at login", isOn: Binding(get: { model.isOn }, set: { model.setEnabled($0) }))
            if model.status == .requiresApproval {
                HStack {
                    Label {
                        Text("Waiting for approval in System Settings > General > Login Items.")
                            .foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.orange)
                    }
                    .font(.caption)
                    Button(Self.openSettingsTitle) { SMAppService.openSystemSettingsLoginItems() }
                        .controlSize(.small)
                }
            }
            if let error = model.error {
                Label(error, systemImage: "xmark.octagon.fill").font(.caption).foregroundStyle(.secondary)
                    .symbolRenderingMode(.multicolor)
            }
        }
        .onAppear { model.refresh() }
    }
}
