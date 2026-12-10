// Probe: volumes, SSD model, NVMe SMART via NVMeSMARTLib CFPlugIn (U), IOBlockStorageDriver throughput. Read-only. Run: swift storage.swift
import Foundation
import IOKit
import IOKit.storage

print("== Mounted volumes (P: FileManager / URLResourceValues) ==")
let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                              .volumeLocalizedFormatDescriptionKey, .volumeIsInternalKey, .volumeIsEncryptedKey, .volumeIsRootFileSystemKey, .volumeTypeNameKey]
for u in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [] {
    guard let v = try? u.resourceValues(forKeys: Set(keys)) else { print("  \(u.path) (could not read volume info)"); continue }
    let gb = { (x: Int?) in String(format: "%.1f GB", Double(x ?? 0) / 1e9) }
    print("  \(u.path) name=\(v.volumeName ?? "") type=\(v.volumeTypeName ?? "") fmt=\(v.volumeLocalizedFormatDescription ?? "") total=\(gb(v.volumeTotalCapacity)) avail=\(gb(v.volumeAvailableCapacity)) availImportant=\(gb(v.volumeAvailableCapacityForImportantUsage.map(Int.init))) internal=\(v.volumeIsInternal ?? false) encrypted=\(v.volumeIsEncrypted ?? false) root=\(v.volumeIsRootFileSystem ?? false)")
}

func first(_ cls: String) -> io_service_t { IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(cls)) }
func prop(_ s: io_service_t, _ k: String) -> Any? { IORegistryEntryCreateCFProperty(s, k as CFString, nil, 0)?.takeRetainedValue() }
let ctl = first("AppleANS3CGv2Controller")
print("== SSD controller (U) ==  model:", prop(ctl, "Model Number") ?? "?", " firmware:", prop(ctl, "Firmware Revision") ?? "?", " (serial omitted)")

print("== Disk throughput: IOBlockStorageDriver Statistics (U, cumulative counters) ==")
func stats() -> (UInt64, UInt64) {
    var it: io_iterator_t = 0; IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &it)
    var r: UInt64 = 0, w: UInt64 = 0
    while case let s = IOIteratorNext(it), s != 0 {
        if let st = prop(s, kIOBlockStorageDriverStatisticsKey) as? [String: Any] {
            r += (st[kIOBlockStorageDriverStatisticsBytesReadKey] as? UInt64) ?? 0; w += (st[kIOBlockStorageDriverStatisticsBytesWrittenKey] as? UInt64) ?? 0
        }
        IOObjectRelease(s)
    }
    return (r, w)
}
let a = stats(); Thread.sleep(forTimeInterval: 1); let b = stats()
print(String(format: "  since boot: read %.1f GB, written %.1f GB; last 1 s: read %.1f KB/s, write %.1f KB/s", Double(a.0) / 1e9, Double(a.1) / 1e9, Double(b.0 - a.0) / 1e3, Double(b.1 - a.1) / 1e3))

print("== NVMe SMART (U: NVMeSMARTLib CFPlugIn) ==")
var it: io_iterator_t = 0
IOServiceGetMatchingServices(kIOMainPortDefault, ["IOPropertyMatch": ["NVMe SMART Capable": true]] as CFDictionary, &it)
var dev = IOIteratorNext(it)
if dev == 0 {  // fall back: walk for property match
    var it2: io_iterator_t = 0
    IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IONVMeBlockStorageDevice"), &it2); dev = IOIteratorNext(it2)
}
print("  SMART-capable service found:", dev != 0)
let kSMARTUserClientTypeID = CFUUIDGetConstantUUIDWithBytes(nil, 0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F, 0xB1, 0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F)
let kSMARTInterfaceID = CFUUIDGetConstantUUIDWithBytes(nil, 0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF, 0xBF, 0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6)
let kIOCFPlugInInterfaceID = CFUUIDGetConstantUUIDWithBytes(nil, 0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4, 0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F)
var plugin: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
var score: Int32 = 0
let kr = IOCreatePlugInInterfaceForService(dev, kSMARTUserClientTypeID, kIOCFPlugInInterfaceID, &plugin, &score)
print("  IOCreatePlugInInterfaceForService ->", String(format: "0x%x", kr))
if kr == KERN_SUCCESS, let plugin {
    var iface: LPVOID?
    let qr = plugin.pointee!.pointee.QueryInterface(plugin, CFUUIDGetUUIDBytes(kSMARTInterfaceID), &iface)
    print("  QueryInterface(SMART) ->", qr)
    if qr == 0, let iface {
        // IONVMeSMARTInterface vtable: IUNKNOWN_C_GUTS (4 pointers), UInt16 version, UInt16 revision, then SMARTReadData(self, NVMeSMARTData*) at offset 40.
        let vtbl = iface.assumingMemoryBound(to: UnsafeMutableRawPointer.self).pointee
        typealias ReadFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Int32
        let read = unsafeBitCast(vtbl.load(fromByteOffset: 40, as: UnsafeRawPointer.self), to: ReadFn.self)
        let buf = UnsafeMutableRawPointer.allocate(byteCount: 512, alignment: 8); buf.initializeMemory(as: UInt8.self, repeating: 0, count: 512)
        let r = read(iface, buf)
        print("  SMARTReadData ->", r)
        if r == 0 {
            let b = buf.assumingMemoryBound(to: UInt8.self)
            func u128lo(_ off: Int) -> UInt64 { buf.loadUnaligned(fromByteOffset: off, as: UInt64.self) }
            let tempK = Int(b[1]) | Int(b[2]) << 8
            print("  critical warning=\(b[0]) temperature=\(tempK - 273) C availableSpare=\(b[3])% spareThreshold=\(b[4])% percentageUsed=\(b[5])%")
            print(String(format: "  dataUnitsRead=%llu (%.2f TB) dataUnitsWritten=%llu (%.2f TB)", u128lo(32), Double(u128lo(32)) * 512000 / 1e12, u128lo(48), Double(u128lo(48)) * 512000 / 1e12))
            print("  powerCycles=\(u128lo(112)) powerOnHours=\(u128lo(128)) unsafeShutdowns=\(u128lo(144)) mediaErrors=\(u128lo(160)) errorLogEntries=\(u128lo(176))")
        }
        // Release interface (IUnknown Release at vtable offset 24)
        typealias Rel = @convention(c) (UnsafeMutableRawPointer) -> UInt32
        _ = unsafeBitCast(vtbl.load(fromByteOffset: 24, as: UnsafeRawPointer.self), to: Rel.self)(iface)
    }
    IODestroyPlugInInterface(plugin)
}
