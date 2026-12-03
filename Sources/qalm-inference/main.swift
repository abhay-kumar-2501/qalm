// qalm-inference: the sandboxed on-device inference XPC service (ONDEVICE-AGENT-PRD 4.9, OD3).
//
// Embedded as qalm.app/Contents/XPCServices/QalmInference.xpc and signed with ONLY
// com.apple.security.app-sandbox (scripts/qalm-inference.entitlements): no network, no file, no
// Apple-event entitlements. The weights arrive as a read-only file handle the host opened; this
// process never opens a path and never touches the network (scripts/build-app.sh checks its
// entitlements and its undefined symbols; scripts/check-isolation.sh checks its sources).
// launchd starts it on the first message. It exits shortly after qalm's last connection goes away
// (InferenceServiceLifetime) and after `unload`, which is the only way to return its Metal memory (OD0 spike).
import Darwin
import Foundation
import QalmInferenceProtocol
import QalmInferenceService
import llama
import os

/// llama.cpp logs to stderr, which goes nowhere in an XPC service (OD0 gotcha G7); forward it.
enum ServiceLog {
    static let logger = Logger(subsystem: QalmInferenceXPCService.serviceName, category: "llama")
}

/// Accepts qalm's connections (launchd only lets the containing app connect) and reports each
/// one's end to `InferenceServiceLifetime`, which ends the process once none is left.
final class ListenerDelegate: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let handler: InferenceServiceHandler
    private let lifetime: InferenceServiceLifetime

    init(handler: InferenceServiceHandler, lifetime: InferenceServiceLifetime) {
        self.handler = handler
        self.lifetime = lifetime
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = QalmInferenceXPCService.makeInterface()
        connection.exportedObject = handler
        lifetime.connectionOpened()
        // @Sendable: NSXPC calls this on its own queue (OD0 gotcha G2).
        let lifetime = self.lifetime
        connection.invalidationHandler = { @Sendable in lifetime.connectionClosed() }
        connection.resume()
        return true
    }
}

llama_log_set({ level, text, _ in
    guard let text else { return }
    let line = String(cString: text)
    if level == GGML_LOG_LEVEL_ERROR {
        ServiceLog.logger.error("\(line, privacy: .public)")
    } else if level == GGML_LOG_LEVEL_WARN {
        ServiceLog.logger.warning("\(line, privacy: .public)")
    } else {
        ServiceLog.logger.debug("\(line, privacy: .public)")
    }
}, nil)
llama_backend_init()

// _exit, not exit: a generation may still be running, and C++ static destructors must not run under it.
let delegate = ListenerDelegate(handler: InferenceServiceHandler(engine: LlamaEngine(), exitProcess: { _exit(0) }),
                                lifetime: InferenceServiceLifetime(exitProcess: { _exit(0) }))
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()   // never returns
