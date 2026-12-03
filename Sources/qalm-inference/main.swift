// qalm-inference: the sandboxed on-device inference XPC service (ONDEVICE-AGENT-PRD 4.9, OD3).
//
// Embedded as qalm.app/Contents/XPCServices/QalmInference.xpc and signed with ONLY
// com.apple.security.app-sandbox (scripts/qalm-inference.entitlements): no network, no file, no
// Apple-event entitlements. The weights arrive as a read-only file handle the host opened; this
// process never opens a path and never touches the network (scripts/build-app.sh checks its
// entitlements and its undefined symbols; scripts/check-isolation.sh checks its sources).
// launchd starts it on the first message. It exits when qalm's connection goes away and on
// `unload`, which is the only way to return its Metal memory (OD0 spike).
import Darwin
import Foundation
import QalmInferenceProtocol
import llama
import os

/// llama.cpp logs to stderr, which goes nowhere in an XPC service (OD0 gotcha G7); forward it.
enum ServiceLog {
    static let logger = Logger(subsystem: QalmInferenceService.serviceName, category: "llama")
}

/// Accepts qalm's connections (launchd only lets the containing app connect) and ends the process
/// when the last one is invalidated: qalm quit, crashed, or its client went idle.
final class ListenerDelegate: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let handler: InferenceServiceHandler
    private let lock = NSLock()
    private var open = 0

    init(handler: InferenceServiceHandler) {
        self.handler = handler
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = QalmInferenceService.makeInterface()
        connection.exportedObject = handler
        lock.withLock { open += 1 }
        // @Sendable: NSXPC calls this on its own queue (OD0 gotcha G2).
        connection.invalidationHandler = { @Sendable [weak self] in self?.connectionEnded() }
        connection.resume()
        return true
    }

    private func connectionEnded() {
        let remaining = lock.withLock { () -> Int in
            open -= 1
            return open
        }
        // _exit, not exit: a generation may still be running on the work queue, and C++ static
        // destructors must not run under it.
        if remaining <= 0 { _exit(0) }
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

let delegate = ListenerDelegate(handler: InferenceServiceHandler(engine: LlamaEngine(), exitProcess: { _exit(0) }))
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()   // never returns
