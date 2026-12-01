import Foundation
import IOKit
import IOKit.hid

/// The lid-angle HID sensor of recent MacBooks (here Mac16,12: Apple vendor 0x05AC, product
/// 0x8104, transport SPU, sensor page 0x20, orientation usage 0x8A). Feature report 1 is three
/// bytes: the report ID, then the angle in degrees as a little-endian 9-bit value. Read-only:
/// only `IOHIDDeviceGetReport` is called. Confined to the owning probe's queue.
final class LidAngleSensor {
    private var device: IOHIDDevice?
    private var opened = false

    deinit {
        if let device, opened { IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }
    }

    /// Finds and opens the sensor once. False when this Mac has none.
    func open() -> Bool {
        if opened { return true }
        guard let matching = IOServiceMatching(kIOHIDDeviceKey) as NSMutableDictionary? else { return false }
        matching[kIOHIDVendorIDKey] = 0x05AC
        matching[kIOHIDPrimaryUsagePageKey] = 0x20      // sensor page
        matching[kIOHIDPrimaryUsageKey] = 0x8A          // orientation
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        guard let dev = IOHIDDeviceCreate(kCFAllocatorDefault, service),
              IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return false }
        device = dev
        opened = true
        return true
    }

    /// The hinge angle in degrees, or nil when the read fails or is implausible.
    func angle() -> Double? {
        guard opened, let device else { return nil }
        var buffer = [UInt8](repeating: 0, count: 8)
        var length = buffer.count
        guard IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 1, &buffer, &length) == kIOReturnSuccess else {
            return nil
        }
        return Self.decode(Array(buffer.prefix(max(0, min(length, buffer.count)))))
    }

    /// `[0x01, lo, hi]` → degrees. nil for another report ID, a short report or a value over 360.
    static func decode(_ report: [UInt8]) -> Double? {
        guard report.count >= 3, report[0] == 1 else { return nil }
        let value = (Int(report[1]) | Int(report[2]) << 8) & 0x1FF
        return value <= 360 ? Double(value) : nil
    }
}
