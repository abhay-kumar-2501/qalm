import Foundation
import QalmCore
import Testing
@testable import QalmSensors

struct StorageTests {
    // MARK: SMART log page

    /// A 512-byte NVMe log page 0x02 shaped like the one this Mac returns: no warning, 26 °C, 100 %
    /// spare (threshold 99), 0 % used, ~25 TB read, ~7.2 TB written, 112 cycles, 311 h, 8 unsafe, 0 errors.
    static func fixturePage() -> [UInt8] {
        var page = [UInt8](repeating: 0, count: 512)
        func put(_ value: UInt64, at offset: Int) {
            for i in 0..<8 { page[offset + i] = UInt8((value >> (8 * UInt64(i))) & 0xFF) }
        }
        page[0] = 0
        page[1] = UInt8((299) & 0xFF); page[2] = UInt8(299 >> 8)   // 299 K = 26 °C
        page[3] = 100; page[4] = 99; page[5] = 0
        put(48_769_531, at: 32)
        put(14_062_500, at: 48)
        put(112, at: 112); put(311, at: 128); put(8, at: 144); put(0, at: 160)
        return page
    }

    @Test func smartPageParses() throws {
        let log = try #require(StorageSMARTProbe.parse(Self.fixturePage()))
        #expect(log.criticalWarning == 0)
        #expect(log.temperatureCelsius == 26)
        #expect(log.availableSpare == 100)
        #expect(log.spareThreshold == 99)
        #expect(log.percentageUsed == 0)
        #expect(log.dataUnitsRead == 48_769_531)
        #expect(log.dataUnitsWritten == 14_062_500)
        #expect(log.powerCycles == 112)
        #expect(log.powerOnHours == 311)
        #expect(log.unsafeShutdowns == 8)
        #expect(log.mediaErrors == 0)
    }

    @Test func smartReadingsConvertUnits() throws {
        let log = try #require(StorageSMARTProbe.parse(Self.fixturePage()))
        let byID = Dictionary(uniqueKeysWithValues: StorageSMARTProbe.readings(log, at: Date()).map { ($0.id, $0.value) })
        #expect(byID.count == 9)
        #expect(byID["storage.smart.dataWritten"]?.number == Double(14_062_500) * 512_000.0)
        #expect(byID["storage.smart.dataRead"]?.number == Double(48_769_531) * 512_000.0)
        #expect(Int(byID["storage.smart.dataWritten"]?.number ?? 0) / 1_000_000_000_000 == 7)
        #expect(byID["storage.smart.criticalWarning"] == .flag(false))
        #expect(byID["storage.smart.powerOnHours"]?.number == 311)
    }

    @Test func smartCriticalWarningBitsSetFlag() throws {
        var page = Self.fixturePage()
        page[0] = 0x04
        let log = try #require(StorageSMARTProbe.parse(page))
        let flag = StorageSMARTProbe.readings(log, at: Date()).first { $0.id == "storage.smart.criticalWarning" }
        #expect(flag?.value == .flag(true))
    }

    @Test func smartShortBufferIsRejected() {
        #expect(StorageSMARTProbe.parse([UInt8](repeating: 0, count: 100)) == nil)
    }

    // MARK: IOBlockStorageDriver deltas

    typealias Counters = StorageThroughputProbe.Counters

    @Test func throughputRatesAndLatency() throws {
        let a = Counters(bytesRead: 1_000_000, bytesWritten: 500_000, opsRead: 100, opsWritten: 50,
                         timeRead: 10_000_000, timeWritten: 5_000_000)
        let b = Counters(bytesRead: 3_000_000, bytesWritten: 700_000, opsRead: 180, opsWritten: 70,
                         timeRead: 26_000_000, timeWritten: 9_000_000)
        let r = try #require(StorageThroughputProbe.rates(previous: a, current: b, interval: 2))
        #expect(r.readBytesPerSecond == 1_000_000)
        #expect(r.writeBytesPerSecond == 100_000)
        // 20 ms of work over 100 operations is 0.2 ms each (nanoseconds in the registry).
        #expect(abs(r.latencyMilliseconds - 0.2) < 1e-9)
    }

    @Test func idleDiskHasZeroLatencyNotNaN() throws {
        let a = Counters(bytesRead: 5, bytesWritten: 5, opsRead: 10, opsWritten: 10, timeRead: 100, timeWritten: 100)
        let r = try #require(StorageThroughputProbe.rates(previous: a, current: a, interval: 1))
        #expect(r.latencyMilliseconds == 0)
        #expect(r.readBytesPerSecond == 0)
    }

    @Test func counterGoingBackwardsOrZeroIntervalGivesNoRate() {
        let a = Counters(bytesRead: 100, bytesWritten: 100, opsRead: 10, opsWritten: 10, timeRead: 100, timeWritten: 100)
        var smaller = a
        smaller.bytesRead = 50
        #expect(StorageThroughputProbe.rates(previous: a, current: smaller, interval: 1) == nil)
        #expect(StorageThroughputProbe.rates(previous: a, current: a, interval: 0) == nil)
    }

    @Test func firstSampleHasTotalsButNoRate() {
        let c = Counters(bytesRead: 10, bytesWritten: 20, opsRead: 1, opsWritten: 1, timeRead: 1, timeWritten: 1)
        let first = StorageThroughputProbe.readings(counters: c, previous: nil, now: 10, date: Date())
        #expect(Set(first.map(\.id)) == ["storage.totalRead", "storage.totalWritten"])
        let second = StorageThroughputProbe.readings(counters: c, previous: (c, 9), now: 10, date: Date())
        #expect(Set(second.map(\.id)) == ["storage.totalRead", "storage.totalWritten", "storage.read", "storage.write", "storage.latency"])
    }

    @Test func statisticsDictionarySumsAcrossDrivers() {
        let stats: [String: Any] = [
            "Bytes (Read)": UInt64(1000), "Bytes (Write)": UInt64(2000), "Operations (Read)": UInt64(3),
            "Operations (Write)": UInt64(4), "Total Time (Read)": UInt64(50), "Total Time (Write)": UInt64(60),
        ]
        var sum = Counters()
        StorageThroughputProbe.add(statistics: stats, to: &sum)
        StorageThroughputProbe.add(statistics: stats, to: &sum)
        #expect(sum == Counters(bytesRead: 2000, bytesWritten: 4000, opsRead: 6, opsWritten: 8, timeRead: 100, timeWritten: 120))
    }

    // MARK: Volumes and identity text

    @Test func volumeListPutsStartupVolumeFirst() {
        let text = StorageVolumesProbe.volumeListText([
            .init(name: "Backup", total: 1_000_000_000_000, isRoot: false),
            .init(name: "Macintosh HD", total: 245_107_195_904, isRoot: true),
        ])
        #expect(text == "Macintosh HD (245 GB) · Backup (1 TB)")
        #expect(StorageVolumesProbe.capacityText(512_000_000) == "512 MB")
        #expect(StorageVolumesProbe.capacityText(1_500_000_000_000) == "1.5 TB")
    }

    @Test func identityValuesAreCleaned() {
        #expect(StorageIdentityProbe.clean("APPLE SSD AP0256Z  ") == "APPLE SSD AP0256Z")
        #expect(StorageIdentityProbe.clean(Data("2973.120".utf8) + Data([0, 0])) == "2973.120")
        #expect(StorageIdentityProbe.clean("") == nil)
        #expect(StorageIdentityProbe.clean(nil) == nil)
    }
}
