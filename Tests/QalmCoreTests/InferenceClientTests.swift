import Darwin
import Foundation
import QalmInferenceProtocol
import Testing
@testable import QalmCore

/// `InferenceClient` against a real in-process NSXPC listener serving `InferenceServiceHandler`
/// with `StubEngine` (no model; see InferenceTestSupport.swift). Time is a `ManualClock` for both
/// the idle timer and the watchdogs; system sleep is a `FakeSleepSource`.
@Suite struct InferenceClientTests {
    private struct Rig {
        let service = InProcessInferenceService()
        let clock = ManualClock()
        let power = FakePowerAssertions()
        let sleep = FakeSleepSource()
        let client: InferenceClient

        init(configuration: InferenceClient.Configuration = .init()) {
            client = InferenceClient(configuration: configuration, connectionFactory: service.factory,
                                     idleClock: clock, watchdogClock: clock, power: power, sleepSource: sleep)
        }

        func loadModel() async throws {
            let (handle, url) = try makeFakeGGUF()
            defer { try? FileManager.default.removeItem(at: url) }
            _ = try await client.loadModel(handle)
        }

        /// Starts a generation that the stub holds until released or cancelled.
        func heldGeneration() async -> Task<InferenceGenerateResult, any Error> {
            service.engine.holdGeneration = true
            let client = self.client
            let task = Task { try await client.generate(InferenceGenerateRequest(prompt: "long", maxTokens: 64)) }
            let engine = service.engine
            _ = await eventually { engine.isGenerating }
            return task
        }
    }

    // MARK: Budget

    @Test func anUnusedClientCostsNothing() async throws {
        let counted = InferenceCounter()
        let clock = ManualClock()
        let power = FakePowerAssertions()
        let sleep = FakeSleepSource()
        let client = InferenceClient(connectionFactory: {
            counted.increment()
            return NSXPCConnection(serviceName: QalmInferenceXPCService.serviceName)
        }, idleClock: clock, watchdogClock: clock, power: power, sleepSource: sleep)

        // No connection (so launchd has started no service process), no timer, no assertion, no observer.
        #expect(counted.value == 0)
        #expect(await client.connectionsMade == 0)
        #expect(await !client.isConnected)
        #expect(clock.sleeperCount == 0)
        #expect(power.begins == 0)
        #expect(sleep.registrations == 0)
        // cancel and unload on an idle client start nothing either.
        await client.cancel()
        await client.unload()
        #expect(counted.value == 0)
        #expect(clock.sleeperCount == 0)
        #expect(sleep.registrations == 0)
        // The client object itself stays tiny (under 1 KB, no buffers).
        #expect(malloc_size(Unmanaged.passUnretained(client).toOpaque()) <= 1_024)
    }

    @Test func idleTimeoutDefaultsToSixtySecondsAndIsClamped() {
        #expect(InferenceClient.Configuration().idleTimeout == .seconds(60))
        #expect(InferenceClient.Configuration(idleTimeout: .seconds(5)).idleTimeout == .seconds(30))
        #expect(InferenceClient.Configuration(idleTimeout: .seconds(900)).idleTimeout == .seconds(300))
        var config = InferenceClient.Configuration(idleTimeout: .seconds(120))
        #expect(config.idleTimeout == .seconds(120))
        config.idleTimeout = .zero
        #expect(config.idleTimeout == .seconds(30))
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
        let deep = String(repeating: "(", count: 65) + "\"a\"" + String(repeating: ")", count: 65)
        await #expect(throws: InferenceError.invalidParameter("grammar nests groups deeper than 64 levels")) {
            try await client.generate(InferenceGenerateRequest(prompt: "hi", maxTokens: 4, grammar: "root ::= " + deep))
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
        #expect(rig.sleep.registrations == 0)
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
        #expect(await rig.client.isObservingSleep)
        // The power assertion was held for the generation only.
        #expect(rig.power.begins == 1)
        #expect(rig.power.ends == 1)
        // Service-side errors come back typed. Default context 4096: a 2101-token prompt leaves no
        // room for 2048 output tokens.
        await #expect(throws: InferenceError.promptTooLong(tokens: 2_101, limit: 2_048)) {
            try await rig.client.generate(InferenceGenerateRequest(prompt: String(repeating: "w ", count: 2_100), maxTokens: 2_048))
        }
    }

    // MARK: Idle unload

    @Test func idleUnloadAfterSixtyQuietSecondsThenReconnectsLazily() async throws {
        let rig = Rig()
        let clock = rig.clock
        let client = rig.client
        let service = rig.service
        try await rig.loadModel()
        #expect(await eventually { clock.sleeperCount == 1 })          // the idle timer, once nothing is in flight

        clock.advance(by: .seconds(40))
        _ = try await client.tokenCount("still busy")                   // activity restarts the timer
        #expect(await eventually { clock.sleeperCount == 1 })
        clock.advance(by: .seconds(50))                                 // 50 s since the last call: not yet
        try await Task.sleep(for: .milliseconds(50))
        #expect(await client.isConnected)
        #expect(service.engine.unloads == 0)

        clock.advance(by: .seconds(10))                                 // 60 s since the last call
        #expect(await eventually { await !client.isConnected })
        #expect(service.engine.unloads == 1)                            // asked the service to exit
        #expect(await eventually { service.exits.value == 1 })
        #expect(await eventually { clock.sleeperCount == 0 })           // no timer left behind
        #expect(rig.sleep.activeObservers == 0)                         // nor a sleep observer

        _ = try? await client.tokenCount("again")
        #expect(await client.connectionsMade == 2)
    }

    // MARK: Interruption, invalidation, watchdog

    @Test func interruptionFailsAGenerationInFlightAndTheNextCallReconnects() async throws {
        let rig = Rig()
        let engine = rig.service.engine
        try await rig.loadModel()
        let running = await rig.heldGeneration()

        // What NSXPC does when the service crashes or is killed.
        let first = try #require(rig.service.clientConnections.first)
        first.interruptionHandler?()
        await #expect(throws: InferenceError.interrupted) { try await running.value }
        #expect(rig.power.ends == rig.power.begins)                     // assertion released
        #expect(await !rig.client.isConnected)

        engine.holdGeneration = false
        #expect(await eventually { !engine.isGenerating })
        #expect(try await rig.client.tokenCount("x y") == 3)
        #expect(await rig.client.connectionsMade == 2)
    }

    @Test func anInterruptedTokenCountRetriesOnceOnAFreshConnection() async throws {
        let rig = Rig()
        let engine = rig.service.engine
        try await rig.loadModel()
        engine.holdTokenize = true
        let client = rig.client
        let counting = Task { try await client.tokenCount("a b") }
        #expect(await eventually { engine.isTokenizing })
        try #require(rig.service.clientConnections.first).interruptionHandler?()
        #expect(await eventually { await client.connectionsMade == 2 })
        engine.holdTokenize = false
        #expect(try await counting.value == 3)
    }

    @Test func invalidationFailsTheCallInFlightWithoutHanging() async throws {
        let rig = Rig()
        let engine = rig.service.engine
        try await rig.loadModel()
        let running = await rig.heldGeneration()

        try #require(rig.service.clientConnections.first).invalidate()
        await #expect(throws: InferenceError.serviceUnavailable) { try await running.value }
        engine.holdGeneration = false
        #expect(await eventually { !engine.isGenerating })
        #expect(try await rig.client.tokenCount("x") == 2)
        #expect(await rig.client.connectionsMade == 2)
    }

    @Test func watchdogTimesOutARunawayGenerationAndDropsTheService() async throws {
        let rig = Rig(configuration: .init(generateTimeout: .seconds(300)))
        let clock = rig.clock
        try await rig.loadModel()
        let running = await rig.heldGeneration()
        #expect(await eventually { clock.sleeperCount == 1 })           // the generation's watchdog

        clock.advance(by: .seconds(300))
        await #expect(throws: InferenceError.timedOut(seconds: 300)) { try await running.value }
        #expect(await !rig.client.isConnected)                          // closing it ends the real service
        #expect(rig.power.ends == rig.power.begins)
        rig.service.engine.holdGeneration = false
    }

    @Test func aTokenCountDuringAGenerationIsBusyAndATimedOutQueryKeepsTheConnection() async throws {
        let rig = Rig(configuration: .init(callTimeout: .seconds(30)))
        let engine = rig.service.engine
        let clock = rig.clock
        let client = rig.client
        try await rig.loadModel()
        let running = await rig.heldGeneration()
        await #expect(throws: InferenceError.busy) { try await client.tokenCount("x") }

        // A query that times out fails alone: the connection survives.
        engine.holdGeneration = false
        _ = try await running.value
        engine.holdTokenize = true
        let counting = Task { try await client.tokenCount("x") }
        #expect(await eventually { engine.isTokenizing && clock.sleeperCount == 1 })
        clock.advance(by: .seconds(30))
        await #expect(throws: InferenceError.timedOut(seconds: 30)) { try await counting.value }
        #expect(await client.isConnected)
        #expect(await client.connectionsMade == 1)
        engine.holdTokenize = false
    }

    // MARK: Cancel and sleep

    @Test func cancelStopsARunningGeneration() async throws {
        let rig = Rig()
        try await rig.loadModel()
        let running = await rig.heldGeneration()
        await rig.client.cancel()
        let result = try await running.value
        #expect(result.stopReason == .cancelled)
        rig.service.engine.holdGeneration = false
    }

    @Test func aCancelledCallerReturnsAtOnceAndTheNextCallWaitsForTheServiceInsteadOfBusy() async throws {
        let rig = Rig()
        try await rig.loadModel()
        let running = await rig.heldGeneration()
        running.cancel()
        await #expect(throws: InferenceError.cancelled) { try await running.value }
        rig.service.engine.holdGeneration = false
        // Sent at once: the client holds it until the cancelled generation has replied.
        let next = try await rig.client.generate(InferenceGenerateRequest(prompt: "next", maxTokens: 4))
        #expect(next.stopReason == .endOfText)
        #expect(await rig.client.connectionsMade == 1)
    }

    @Test func systemSleepStopsAGenerationWithARetryableError() async throws {
        let rig = Rig()
        let engine = rig.service.engine
        try await rig.loadModel()
        let running = await rig.heldGeneration()
        #expect(rig.sleep.activeObservers == 1)

        rig.sleep.fireWillSleep()
        await #expect(throws: InferenceError.suspendedForSleep) { try await running.value }
        #expect(await eventually { !engine.isGenerating })               // the service was told to stop
        #expect(rig.power.ends == rig.power.begins)
        #expect(await rig.client.isConnected)                            // the model stays loaded
        engine.holdGeneration = false
        let retried = try await rig.client.generate(InferenceGenerateRequest(prompt: "again", maxTokens: 4))
        #expect(retried.stopReason == .endOfText)
    }

    @Test func unloadEndsTheServiceAndTheNextCallReconnects() async throws {
        let rig = Rig()
        try await rig.loadModel()
        await rig.client.unload()
        #expect(await !rig.client.isConnected)
        #expect(rig.service.engine.unloads == 1)
        let exits = rig.service.exits
        #expect(await eventually { exits.value == 1 })
        await #expect(throws: InferenceError.modelNotLoaded) { try await rig.client.tokenCount("x") }
        #expect(await rig.client.connectionsMade == 2)
    }
}
