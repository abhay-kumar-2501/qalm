import Foundation
import IOKit
import QalmCore

/// NVMe SMART health log through the `NVMeSMARTLib` CFPlugIn (spec 4.5 "Storage", class U: an
/// undocumented plug-in interface of a public framework, no permission and no root). Its own probe
/// so the hub reuses the last readings for an hour (`minimumInterval`). The interface is released
/// and the plug-in destroyed after every read. The log's temperature is not a leaf here
/// (`thermal.ssd` owns it); the drive serial is not part of this page.
final class StorageSMARTProbe: SensorProbe, @unchecked Sendable {
    static let id = "storage.smart"
    static let isUndocumented = true
    static let title = "SSD health (NVMe SMART)"
    static let metricIDs: [MetricID] = [
        "storage.smart.percentUsed", "storage.smart.spare", "storage.smart.dataWritten", "storage.smart.dataRead",
        "storage.smart.powerCycles", "storage.smart.powerOnHours", "storage.smart.unsafeShutdowns",
        "storage.smart.mediaErrors", "storage.smart.criticalWarning",
    ]

    var minimumInterval: TimeInterval { 3600 }
    /// A plug-in load plus one read; measured on this Mac, with generous headroom.
    var budget: TimeInterval { 0.5 }

    /// The fields of NVMe log page 0x02 that qalm shows. 128-bit counters keep their low 64 bits.
    struct Log: Equatable {
        var criticalWarning: UInt8
        var temperatureCelsius: Int
        var availableSpare: UInt8
        var spareThreshold: UInt8
        var percentageUsed: UInt8
        var dataUnitsRead: UInt64
        var dataUnitsWritten: UInt64
        var powerCycles: UInt64
        var powerOnHours: UInt64
        var unsafeShutdowns: UInt64
        var mediaErrors: UInt64
    }

    /// One "data unit" is 1000 sectors of 512 bytes.
    static let bytesPerDataUnit = 512_000.0

    func discover() -> [MetricDescriptor] {
        guard Self.readLog() != nil else { return [] }
        let src = MetricSource.undocumentedKey("NVMeSMARTLib CFPlugIn SMARTReadData (log page 0x02)")
        let note = "Read at most once an hour"
        return [
            .leaf("storage.smart.percentUsed", "SSD wear", short: "WEAR", unit: .percent, source: src, maxDemand: .slow,
                  range: 0...100, warnAbove: 80, criticalAbove: 95, note: "Percentage of rated endurance used. " + note),
            .leaf("storage.smart.spare", "Spare capacity", short: "SPAR", unit: .percent, source: src, maxDemand: .slow,
                  range: 0...100, warnBelow: 20, criticalBelow: 10, note: note),
            .leaf("storage.smart.dataWritten", "Data written (lifetime)", short: "DWR", unit: .bytes, source: src,
                  maxDemand: .slow, note: "Data units × 512 000 bytes. " + note),
            .leaf("storage.smart.dataRead", "Data read (lifetime)", short: "DRD", unit: .bytes, source: src,
                  maxDemand: .slow, note: "Data units × 512 000 bytes. " + note),
            .leaf("storage.smart.powerCycles", "Power cycles", short: "CYC", unit: .count, source: src, maxDemand: .slow,
                  note: note),
            .leaf("storage.smart.powerOnHours", "Power-on time", short: "HRS", unit: .hours, source: src, maxDemand: .slow,
                  note: note),
            .leaf("storage.smart.unsafeShutdowns", "Unsafe shutdowns", short: "USD", unit: .count, source: src,
                  maxDemand: .slow, note: note),
            .leaf("storage.smart.mediaErrors", "Media errors", short: "ERR", unit: .count, source: src, maxDemand: .slow,
                  warnAbove: 1, note: note),
            .leaf("storage.smart.criticalWarning", "SSD critical warning", short: "WARN", unit: .none, source: src,
                  maxDemand: .slow, note: "True when the drive raises any critical warning bit. " + note),
        ]
    }

    func sample() -> [MetricReading] {
        guard let log = Self.readLog() else { return [] }
        return Self.readings(log, at: Date())
    }

    // MARK: Pure parsing

    /// Parses the 512-byte log page. nil when the buffer is too short.
    static func parse(_ buffer: [UInt8]) -> Log? {
        guard buffer.count >= 192 else { return nil }
        func u64(_ offset: Int) -> UInt64 {
            var v: UInt64 = 0
            for i in 0..<8 { v |= UInt64(buffer[offset + i]) << (8 * UInt64(i)) }
            return v
        }
        let kelvin = Int(buffer[1]) | Int(buffer[2]) << 8
        return Log(criticalWarning: buffer[0], temperatureCelsius: kelvin - 273, availableSpare: buffer[3],
                   spareThreshold: buffer[4], percentageUsed: buffer[5],
                   dataUnitsRead: u64(32), dataUnitsWritten: u64(48), powerCycles: u64(112), powerOnHours: u64(128),
                   unsafeShutdowns: u64(144), mediaErrors: u64(160))
    }

    static func readings(_ log: Log, at date: Date) -> [MetricReading] {
        [
            .number("storage.smart.percentUsed", Double(log.percentageUsed), at: date),
            .number("storage.smart.spare", Double(log.availableSpare), at: date),
            .number("storage.smart.dataWritten", Double(log.dataUnitsWritten) * bytesPerDataUnit, at: date),
            .number("storage.smart.dataRead", Double(log.dataUnitsRead) * bytesPerDataUnit, at: date),
            .number("storage.smart.powerCycles", Double(log.powerCycles), at: date),
            .number("storage.smart.powerOnHours", Double(log.powerOnHours), at: date),
            .number("storage.smart.unsafeShutdowns", Double(log.unsafeShutdowns), at: date),
            .number("storage.smart.mediaErrors", Double(log.mediaErrors), at: date),
            .flag("storage.smart.criticalWarning", log.criticalWarning != 0, at: date),
        ]
    }

    // MARK: Plug-in read

    private static var userClientTypeID: CFUUID? { CFUUIDGetConstantUUIDWithBytes(
        nil, 0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F, 0xB1, 0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F) }
    private static var interfaceID: CFUUID? { CFUUIDGetConstantUUIDWithBytes(
        nil, 0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF, 0xBF, 0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6) }
    private static var plugInInterfaceID: CFUUID? { CFUUIDGetConstantUUIDWithBytes(
        nil, 0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4, 0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F) }

    static func readLog() -> Log? {
        guard let page = readRawPage() else { return nil }
        return parse(page)
    }

    /// IONVMeSMARTInterface vtable: IUnknown (reserved, QueryInterface, AddRef, Release = 4 pointers),
    /// UInt16 version and revision (padded to 8), then SMARTReadData(self, buffer) at offset 40.
    static func readRawPage() -> [UInt8]? {
        var iterator: io_iterator_t = 0
        let match = ["IOPropertyMatch": ["NVMe SMART Capable": true]] as CFDictionary
        guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        let device = IOIteratorNext(iterator)
        guard device != 0 else { return nil }
        defer { IOObjectRelease(device) }

        var plugin: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        guard IOCreatePlugInInterfaceForService(device, userClientTypeID, plugInInterfaceID, &plugin, &score) == KERN_SUCCESS,
              let plugin else { return nil }
        defer { IODestroyPlugInInterface(plugin) }

        var interface: LPVOID?
        guard let queryInterface = plugin.pointee?.pointee.QueryInterface,
              queryInterface(plugin, CFUUIDGetUUIDBytes(interfaceID), &interface) == 0,
              let interface else { return nil }
        let vtable = interface.assumingMemoryBound(to: UnsafeMutableRawPointer.self).pointee
        typealias ReadFunction = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Int32
        typealias ReleaseFunction = @convention(c) (UnsafeMutableRawPointer) -> UInt32
        let release = unsafeBitCast(vtable.load(fromByteOffset: 24, as: UnsafeRawPointer.self), to: ReleaseFunction.self)
        defer { _ = release(interface) }
        let read = unsafeBitCast(vtable.load(fromByteOffset: 40, as: UnsafeRawPointer.self), to: ReadFunction.self)

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 512, alignment: 8)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: 512)
        guard read(interface, buffer) == 0 else { return nil }
        return Array(UnsafeRawBufferPointer(start: buffer, count: 512))
    }
}
