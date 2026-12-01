import Dispatch
import Foundation
import QalmCore
import Testing
@testable import QalmSensors

struct MemoryStatsTests {
    typealias Counts = MemoryStatsProbe.VMCounts

    @Test func activityMonitorBreakdown() {
        // Page counts in the shape recorded on the target Mac (16 KB pages).
        let counts = Counts(free: 12_000, speculative: 1_000, wired: 160_000, anonymous: 400_000, external: 150_000,
                            purgeable: 20_000, compressor: 300_000, compressions: 0, swapOuts: 0)
        let b = MemoryStatsProbe.breakdown(counts, pageSize: 16_384)
        let page = 16_384.0
        #expect(b.app == 380_000 * page)          // internal − purgeable
        #expect(b.cached == 170_000 * page)       // external + purgeable
        #expect(b.compressed == 300_000 * page)
        #expect(b.wired == 160_000 * page)
        #expect(b.free == 11_000 * page)          // free − speculative
        #expect(b.used == (380_000 + 160_000 + 300_000) * page)
    }

    @Test func breakdownNeverGoesNegative() {
        let b = MemoryStatsProbe.breakdown(Counts(free: 1, speculative: 5, anonymous: 2, purgeable: 9), pageSize: 4096)
        #expect(b.app == 0)
        #expect(b.free == 0)
    }

    @Test func compressionAndSwapOutRates() throws {
        let a = Counts(compressions: 105_500_000, swapOuts: 642_000)
        let b = Counts(compressions: 105_500_300, swapOuts: 642_010)
        let r = try #require(MemoryStatsProbe.rates(previous: a, current: b, seconds: 2))
        #expect(r.compressions == 150)
        #expect(r.swapOuts == 5)
        #expect(MemoryStatsProbe.rates(previous: b, current: a, seconds: 2) == nil)   // counter reset
        #expect(MemoryStatsProbe.rates(previous: a, current: b, seconds: 0) == nil)
    }

    @Test func decodesSwapUsage() throws {
        // struct xsw_usage: total, avail, used (u64 LE), pagesize (u32), encrypted (u32).
        func le64(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8((v >> (8 * UInt64($0))) & 0xFF) } }
        let total: UInt64 = 4_294_967_296, used: UInt64 = 2_861_563_904
        let bytes = le64(total) + le64(total - used) + le64(used) + [0, 0x40, 0, 0] + [1, 0, 0, 0]
        let swap = try #require(MemoryStatsProbe.decodeSwap(bytes))
        #expect(swap.total == total)
        #expect(swap.used == used)
        #expect(MemoryStatsProbe.decodeSwap(Array(bytes.prefix(20))) == nil)
        #expect(MemoryStatsProbe.decodeSwap(le64(1) + le64(0) + le64(2)) == nil)   // used > total
        #expect(MemoryStatsProbe.decodeSwap([UInt8](repeating: 0, count: 32)) == .init(total: 0, used: 0))
    }

    @Test func liveSwapMatchesTheStruct() throws {
        let swap = try #require(MemoryStatsProbe.readSwap())
        #expect(swap.used <= swap.total)
        let counts = try #require(MemoryStatsProbe.readCounts())
        #expect(counts.wired > 0)
    }
}

struct MemoryPressureTests {
    @Test func pressurePercentIsHundredMinusLevel() {
        #expect(MemoryPressureProbe.pressure(memorystatusLevel: 54) == 46)
        #expect(MemoryPressureProbe.pressure(memorystatusLevel: 0) == 100)
        #expect(MemoryPressureProbe.pressure(memorystatusLevel: 101) == nil)
        #expect(MemoryPressureProbe.pressure(memorystatusLevel: -1) == nil)
        #expect(MemoryPressureProbe.pressure(memorystatusLevel: nil) == nil)
    }

    @Test func pressureLevelWords() {
        #expect(MemoryPressureProbe.levelText(Int32(1)) == "Normal")
        #expect(MemoryPressureProbe.levelText(Int32(2)) == "Warning")
        #expect(MemoryPressureProbe.levelText(Int32(4)) == "Critical")
        #expect(MemoryPressureProbe.levelText(Int32(0)) == nil)
        #expect(MemoryPressureProbe.levelText(Int32(3)) == nil)
        #expect(MemoryPressureProbe.levelText(nil as Int32?) == nil)
    }

    @Test func dispatchEventLevelWords() {
        #expect(MemoryPressureProbe.levelText(DispatchSource.MemoryPressureEvent.normal) == "Normal")
        #expect(MemoryPressureProbe.levelText(DispatchSource.MemoryPressureEvent.warning) == "Warning")
        #expect(MemoryPressureProbe.levelText(DispatchSource.MemoryPressureEvent([.warning, .critical])) == "Critical")
        #expect(MemoryPressureProbe.levelText(DispatchSource.MemoryPressureEvent([])) == nil)
    }

    @Test func eventsStartAndStopCleanly() {
        let probe = MemoryPressureProbe()
        #expect(probe.hasEvents)
        probe.startEvents { _ in }
        probe.startEvents { _ in }   // second start is a no-op
        probe.stopEvents()
        probe.stopEvents()
    }
}
