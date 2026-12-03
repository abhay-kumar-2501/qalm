import Darwin
import Foundation
import QalmInferenceProtocol
import Testing
@testable import QalmCore

/// `InferenceClient` against a real in-process NSXPC listener serving `InferenceServiceHandler`
/// with `StubEngine` (no model; see InferenceTestSupport.swift). Time is a `ManualClock`.
@Suite struct InferenceClientTests {
    private struct Rig {
        let service = InProcessInferenceService()
        let clock = ManualClock()
        let power = FakePowerAssertions()
        let client: InferenceClient

        init(configuration: InferenceClient.Configuration = .init()) {
            client = InferenceClient(configuration: configuration, connectionFactory: service.factory,
                                     clock: clock, power: power)
        }

        func loadModel() async throws {
            let (handle, url) = try makeFakeGGUF()
            defer { try? FileManager.default.removeItem(at: url) }
            _ = try await client.loadModel(handle)
        }
    }

    // MARK: Budget

    @Test func anUnusedClientCostsNothing() async throws {
        let counted = Counter()
        let clock = ManualClock()
        let power = FakePowerAssertions()
        let client = InferenceClient(connectionFactory: {
            counted.increment()
            return NSXPCConnection(serviceName: QalmInferenceService.serviceName)
        }, clock: clock, power: power)

        // No connection (so launchd has started no service process), no timer, no assertion.
        #expect(counted.value == 0)
        #expect(await client.connectionsMade == 0)
        #expect(await !client.isConnected)
        #expect(clock.sleeperCount == 0)
        #expect(power.begins == 0)
        // cancel and unload on an idle client start nothing either.
        await client.cancel()
        await client.unload()
        #expect(counted.value == 0)
        #expect(clock.sleeperCount == 0)
        // The client object itself stays tiny (under 1 KB, no buffers).
        #expect(malloc_size(Unmanaged.passUnretained(client).toOpaque()) <= 1_024)
    }

    @Test func invalidRequestsNeverConnect() async throws {
        let rig = Rig()
        let client = rig.client
        await #expect(throws: InferenceError.emptyPrompt) {
            try await client.generate(InferenceGenerateRequest(prompt: "", maxTokens: 4))
        }
        for bad in [0, -5, 1_000_000] {
            await #expect(throws: InferenceError.maxTokensOutOfRange(requested: bad, limit: InferenceLimits.service.maxOutputTokens)) {
                try await client.generate(InferenceGenerateRequest(prompt: "hi", maxTokens: bad))
            }
        }
        await #expect(throws: InferenceError.self) {
            try await client.generate(InferenceGenerateRequest(prompt: "hi", maxTokens: 4, temperature: .nan))
        }
        let huge = String(repeating: "x", count: InferenceLimits.service.maxPromptBytes + 1)
        await #expect(throws: InferenceError.promptTooLong(tokens: nil, limit: InferenceLimits.service.maxPromptTokens)) {
            try await client.generate(InferenceGenerateRequest(prompt: huge, maxTokens: 4))
        }
        await #expect(throws: InferenceError.promptTooLong(tokens: nil, limit: InferenceLimits.service.maxPromptTokens)) {
            try await client.tokenCount(huge)
        }
        let devNull = try #require(FileHandle(forReadingAtPath: "/dev/null"))
        await #expect(throws: InferenceError.badModelHandle("not a regular file")) {
            try await client.loadModel(devNull)
        }
        let (notGGUF, url) = try makeFakeGGUF(contents: Data(count: 64))
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: InferenceError.badModelHandle("not a GGUF file")) {
            try await client.loadModel(notGGUF)
        }
        #expect(await client.connectionsMade == 0)
        #expect(rig.power.begins == rig.power.ends)
    }

    // MARK: Round trip

    @Test func loadGenerateAndCountOverXPC() async throws {
        let rig = Rig()
        try await rig.loadModel()
        let result = try await rig.client.generate(InferenceGenerateRequest(prompt: "one two", maxTokens: 4))
        #expect(result.text == "ok")
        #expect(result.promptTokens == 3)
        #expect(try await rig.client.tokenCount("a b c") == 4)
        #expect(await rig.client.connectionsMade == 1)
        // The power assertion was held for the generation only.
        #expect(rig.power.begins == 1)
        #expect(rig.power.ends == 1)
        // Service-side errors come back typed.
        // Default context 4096: a 2101-token prompt leaves no room for 2048 output tokens.
        await #expect(throws: InferenceError.promptTooLong(tokens: 2_101, limit: 2_048)) {
            try await rig.client.generate(InferenceGenerateRequest(prompt: String(repeating: "w ", count: 2_100), maxTokens: 2_048))
        }
    }

    // MARK: Idle exit

    @Test func idleExitAfterThreeQuietMinutesThenReconnectsLazily() async throws {
        let rig = Rig()
        try await rig.loadModel()
        #expect(await eventually { rig.clock.sleeperCount == 1 })     // the idle timer, once nothing is in flight

        rig.clock.advance(by: .seconds(120))
        _ = try await rig.client.tokenCount("still busy")             // activity restarts the timer
        #expect(await eventually { rig.clock.sleeperCount == 1 })
        rig.clock.advance(by: .seconds(150))                           // 150 s since the last call: not yet
        try await Task.sleep(for: .milliseconds(50))
        #expect(await rig.client.isConnected)
        #expect(rig.service.engine.unloads == 0)

        rig.clock.advance(by: .seconds(30))                            // 180 s since the last call
        #expect(await eventually { await !rig.client.isConnected })
        #expect(rig.service.engine.unloads == 1)                       // asked the service to exit
        #expect(await eventually { rig.service.exits.value == 1 })
        #expect(await eventually { rig.clock.sleeperCount == 0 })      // no timer left behind

        _ = try? await rig.client.tokenCount("again")
        #expect(await rig.client.connectionsMade == 2)
    }

    // MARK: Interruption, invalidation, watchdog, cancel

    @Test func interruptionFailsTheCallInFlightAndTheNextCallReconnects() async throws {
        let rig = Rig()
        try await rig.loadModel()
        rig.service.engine.holdGeneration = true
        let client = rig.client
        let running = Task { try await client.generate(InferenceGenerateRequest(prompt: "long", maxTokens: 64)) }
        #expect(await eventually { rig.service.engine.isGenerating })

        // What NSXPC does when the service crashes or the Mac sleeps and wakes.
        let first = try #require(rig.service.clientConnections.first)
        first.interruptionHandler?()
        await #expect(throws: InferenceError.interrupted) { try await running.value }
        #expect(rig.power.ends == rig.power.begins)                    // assertion released
        #expect(await !client.isConnected)

        rig.service.engine.holdGeneration = false
        #expect(try await client.tokenCount("x y") == 3)
        #expect(await client.connectionsMade == 2)
    }

    @Test func invalidationFailsTheCallInFlightWithoutHanging() async throws {
        let rig = Rig()
        try await rig.loadModel()
        rig.service.engine.holdGeneration = true
        let client = rig.client
        let running = Task { try await client.generate(InferenceGenerateRequest(prompt: "long", maxTokens: 64)) }
        #expect(await eventually { rig.service.engine.isGenerating })

        try #require(rig.service.clientConnections.first).invalidate()
        await #expect(throws: InferenceError.serviceUnavailable) { try await running.value }
        rig.service.engine.holdGeneration = false
        #expect(await eventually { !rig.service.engine.isGenerating })
        #expect(try await client.tokenCount("x") == 2)
        #expect(await client.connectionsMade == 2)
    }

    @Test func watchdogTimesOutARunawayGenerationAndDropsTheService() async throws {
        let rig = Rig(configuration: .init(generateTimeout: .seconds(300)))
        try await rig.loadModel()
        rig.service.engine.holdGeneration = true
        let client = rig.client
        let running = Task { try await client.generate(InferenceGenerateRequest(prompt: "long", maxTokens: 64)) }
        #expect(await eventually { rig.service.engine.isGenerating && rig.clock.sleeperCount == 1 })

        rig.clock.advance(by: .seconds(300))
        await #expect(throws: InferenceError.timedOut(seconds: 300)) { try await running.value }
        #expect(await !client.isConnected)                             // closing it ends the real service
        #expect(rig.power.ends == rig.power.begins)
        rig.service.engine.holdGeneration = false
    }

    @Test func cancelStopsARunningGeneration() async throws {
        let rig = Rig()
        try await rig.loadModel()
        rig.service.engine.holdGeneration = true
        let client = rig.client
        let running = Task { try await client.generate(InferenceGenerateRequest(prompt: "long", maxTokens: 64)) }
        #expect(await eventually { rig.service.engine.isGenerating })
        await client.cancel()
        let result = try await running.value
        #expect(result.stopReason == .cancelled)
        rig.service.engine.holdGeneration = false
    }

    @Test func cancellingTheCallersTaskReturnsPromptlyAndStopsTheService() async throws {
        let rig = Rig()
        try await rig.loadModel()
        rig.service.engine.holdGeneration = true
        let client = rig.client
        let running = Task { try await client.generate(InferenceGenerateRequest(prompt: "long", maxTokens: 64)) }
        #expect(await eventually { rig.service.engine.isGenerating })
        running.cancel()
        await #expect(throws: InferenceError.cancelled) { try await running.value }
        // The service was told to stop too.
        #expect(await eventually { !rig.service.engine.isGenerating })
        rig.service.engine.holdGeneration = false
    }

    @Test func unloadEndsTheServiceAndTheNextCallReconnects() async throws {
        let rig = Rig()
        try await rig.loadModel()
        await rig.client.unload()
        #expect(await !rig.client.isConnected)
        #expect(rig.service.engine.unloads == 1)
        #expect(await eventually { rig.service.exits.value == 1 })
        await #expect(throws: InferenceError.modelNotLoaded) { try await rig.client.tokenCount("x") }
        #expect(await rig.client.connectionsMade == 2)
    }
}
