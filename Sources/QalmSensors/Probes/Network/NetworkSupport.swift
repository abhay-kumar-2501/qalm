import Darwin
import Foundation
import SystemConfiguration

/// Shared reads for the Network probes: SCDynamicStore state, the routing table, per-interface
/// 64-bit counters. All public API. Pure parsers are separate so tests can feed fixtures.
enum NetworkSystem {
    // MARK: SCDynamicStore

    static func makeStore() -> SCDynamicStore? {
        SCDynamicStoreCreate(nil, "qalm.network" as CFString, nil, nil)
    }

    /// "State:/Network/Global/IPv4" and friends.
    static func globalState(_ store: SCDynamicStore?, _ key: String) -> [String: Any]? {
        guard let store else { return nil }
        return SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any]
    }

    static func primaryInterface(_ store: SCDynamicStore?) -> String? {
        let name = globalState(store, "State:/Network/Global/IPv4")?["PrimaryInterface"] as? String
        // IPv6-only networks have no IPv4 global entry.
        return name ?? globalState(store, "State:/Network/Global/IPv6")?["PrimaryInterface"] as? String
    }

    // MARK: VPN

    /// A tunnel interface name: `utun*`, `ipsec*`, `ppp*`.
    static func isTunnelName(_ name: String) -> Bool {
        name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp")
    }

    /// True only when the primary interface or an interface holding a scoped default route is a
    /// tunnel. The mere presence of `utun` interfaces (iCloud Private Relay, Continuity) means nothing.
    static func isVPN(primaryInterface: String?, scopedDefaultInterfaces: [String]) -> Bool {
        if let primaryInterface, isTunnelName(primaryInterface) { return true }
        return scopedDefaultInterfaces.contains(where: isTunnelName)
    }

    // MARK: Routing table (scoped default routes)

    private static let rtfIfScope: Int32 = 0x0100_0000

    /// Interfaces that hold an interface-scoped default route (IPv4 or IPv6).
    static func scopedDefaultInterfaces() -> [String] {
        guard let data = sysctlData([CTL_NET, PF_ROUTE, 0, 0, NET_RT_DUMP, 0]) else { return [] }
        return data.withUnsafeBytes { scopedDefaultInterfaces(inRouteDump: $0, nameForIndex: interfaceName) }
    }

    /// Walks `rt_msghdr` messages followed by their sockaddrs. Pure; `nameForIndex` is injected.
    static func scopedDefaultInterfaces(inRouteDump buffer: UnsafeRawBufferPointer,
                                        nameForIndex: (UInt16) -> String?) -> [String] {
        var names: [String] = []
        let headerSize = MemoryLayout<rt_msghdr>.size
        var offset = 0
        while offset + headerSize <= buffer.count {
            let hdr = buffer.loadUnaligned(fromByteOffset: offset, as: rt_msghdr.self)
            let length = Int(hdr.rtm_msglen)
            guard length >= headerSize, offset + length <= buffer.count else { break }
            defer { offset += length }
            guard hdr.rtm_flags & rtfIfScope != 0 else { continue }
            // Sockaddrs follow in bit order of rtm_addrs (RTA_DST = 1, RTA_GATEWAY = 2, RTA_NETMASK = 4, ...).
            var cursor = offset + headerSize
            var dst: (family: UInt8, allZero: Bool)?
            var maskAllZero = true
            var gatewayIsLinkLocal = false
            for bit in 0..<8 where hdr.rtm_addrs & (1 << Int32(bit)) != 0 {
                guard cursor < offset + length else { break }
                let saLen = Int(buffer[cursor])
                let family = cursor + 1 < buffer.count ? buffer[cursor + 1] : 0
                let used = min(saLen, offset + length - cursor)
                // Address bytes: sockaddr_in at 4..<8, sockaddr_in6 at 8..<24.
                let (start, end) = family == UInt8(AF_INET6) ? (8, 24) : (4, 8)
                var zero = true
                if used > start { for i in start..<min(end, used) where buffer[cursor + i] != 0 { zero = false } }
                if bit == 0 { dst = (family, zero) }
                if bit == 1, family == UInt8(AF_INET6), used > 9, buffer[cursor + 8] == 0xFE, buffer[cursor + 9] & 0xC0 == 0x80 {
                    // macOS installs a scoped fe80:: default on every utun interface without any VPN.
                    gatewayIsLinkLocal = true
                }
                if bit == 2 { maskAllZero = zero }
                cursor += saLen == 0 ? 4 : (saLen + 3) & ~3
            }
            guard let dst, dst.allZero, maskAllZero, !gatewayIsLinkLocal,
                  dst.family == UInt8(AF_INET) || dst.family == UInt8(AF_INET6),
                  let name = nameForIndex(hdr.rtm_index), !names.contains(name) else { continue }
            names.append(name)
        }
        return names
    }

    static func interfaceName(_ index: UInt16) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        guard if_indextoname(UInt32(index), &buffer) != nil else { return nil }
        return text(buffer)
    }

    // MARK: 64-bit interface counters

    struct Counters: Equatable {
        var received: UInt64
        var sent: UInt64
    }

    /// `if_data64` byte counters for one interface through `sysctl(NET_RT_IFLIST2)`. The 32-bit
    /// `getifaddrs` counters wrap at 4 GB and are not used.
    static func counters(interface: String) -> Counters? {
        let index = if_nametoindex(interface)
        guard index != 0,
              let data = sysctlData([CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(index)]) else { return nil }
        return data.withUnsafeBytes { parseInterfaceList2($0)[UInt16(truncatingIfNeeded: index)] }
    }

    /// Parses `if_msghdr2` messages (type RTM_IFINFO2) into counters by interface index. Pure.
    static func parseInterfaceList2(_ buffer: UnsafeRawBufferPointer) -> [UInt16: Counters] {
        var out: [UInt16: Counters] = [:]
        let size = MemoryLayout<if_msghdr2>.size
        var offset = 0
        while offset + 4 <= buffer.count {
            let length = Int(buffer.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
            guard length >= 4, offset + length <= buffer.count else { break }
            defer { offset += length }
            guard length >= size, Int32(buffer[offset + 3]) == RTM_IFINFO2 else { continue }
            let msg = buffer.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
            out[msg.ifm_index] = Counters(received: msg.ifm_data.ifi_ibytes, sent: msg.ifm_data.ifi_obytes)
        }
        return out
    }

    /// Bits per second between two counter reads of the same interface. nil on a counter reset
    /// (the interface was recreated, so a counter went backwards), a different interface or a
    /// non-positive interval; the caller then re-baselines.
    static func bitRates(previous: (interface: String, counters: Counters, at: TimeInterval)?,
                         interface: String, current: Counters, at now: TimeInterval) -> (down: Double, up: Double)? {
        guard let previous, previous.interface == interface, now > previous.at,
              current.received >= previous.counters.received, current.sent >= previous.counters.sent else { return nil }
        let dt = now - previous.at
        return (Double(current.received - previous.counters.received) * 8 / dt,
                Double(current.sent - previous.counters.sent) * 8 / dt)
    }

    // MARK: Addresses

    struct InterfaceAddress: Equatable {
        var interface: String
        var family: Int32
        var address: String
    }

    static func interfaceAddresses() -> [InterfaceAddress] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var out: [InterfaceAddress] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let sa = entry.pointee.ifa_addr else { continue }
            let family = Int32(sa.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(sa.pointee.sa_len)
            guard getnameinfo(sa, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            out.append(InterfaceAddress(interface: String(cString: entry.pointee.ifa_name), family: family,
                                        address: text(host)))
        }
        return out
    }

    /// The first IPv4 address, and the first IPv6 address that is not link-local, of `interface`.
    static func pickAddresses(_ all: [InterfaceAddress], interface: String) -> (ipv4: String?, ipv6: String?) {
        let own = all.filter { $0.interface == interface }
        let v4 = own.first { $0.family == AF_INET }?.address
        let v6 = own.first { $0.family == AF_INET6 && !$0.address.lowercased().hasPrefix("fe80") }?.address
        return (v4, v6.map { $0.split(separator: "%").first.map(String.init) ?? $0 })
    }

    // MARK: sysctl

    private static func sysctlData(_ mib: [Int32]) -> Data? {
        var name = mib
        var length = 0
        guard sysctl(&name, UInt32(name.count), nil, &length, nil, 0) == 0, length > 0 else { return nil }
        for _ in 0..<3 {
            var buffer = [UInt8](repeating: 0, count: length + length / 8 + 256)
            var size = buffer.count
            if sysctl(&name, UInt32(name.count), &buffer, &size, nil, 0) == 0 {
                return Data(buffer.prefix(size))
            }
            guard errno == ENOMEM else { return nil }
            length *= 2
        }
        return nil
    }
}

private func text(_ chars: [CChar]) -> String {
    String(decoding: chars.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

/// Calls `onChange` (on a private queue) when any of the given SCDynamicStore keys or patterns changes.
///
/// The callback context is a box the store itself retains (`retain`/`release` in the context), so a
/// callback can never reach a freed box, even if this watcher is released while the store is still
/// registered. `deinit` stops the watcher, which detaches the store from its queue and drops OUR
/// reference to it; SystemConfiguration frees the store and box a moment later on its own queue.
/// Callers must serialise `start`/`stop` (the probes call them from one place).
final class NetworkStoreWatcher: @unchecked Sendable {
    private final class Box { let handler: @Sendable () -> Void; init(_ h: @escaping @Sendable () -> Void) { handler = h } }

    private let keys: [String]
    private let patterns: [String]
    private let queue = DispatchQueue(label: "qalm.network.store", qos: .utility)
    private let lock = NSLock()
    private static let queueKey = DispatchSpecificKey<Void>()
    private var store: SCDynamicStore?

    /// True between a successful `start` and `stop`. Internal for tests.
    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return store != nil }

    init(keys: [String], patterns: [String] = []) {
        self.keys = keys
        self.patterns = patterns
        queue.setSpecific(key: Self.queueKey, value: ())
    }

    deinit { stop() }

    func start(_ onChange: @escaping @Sendable () -> Void) {
        stop()
        let box = Box(onChange)
        var context = SCDynamicStoreContext(
            version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
            retain: { info in _ = Unmanaged<Box>.fromOpaque(info).retain(); return info },
            release: { info in Unmanaged<Box>.fromOpaque(info).release() },
            copyDescription: nil)
        guard let store = SCDynamicStoreCreate(nil, "qalm.network.watch" as CFString, { _, _, info in
            guard let info else { return }
            Unmanaged<Box>.fromOpaque(info).takeUnretainedValue().handler()
        }, &context) else { return }
        SCDynamicStoreSetNotificationKeys(store, keys as CFArray, patterns as CFArray)
        SCDynamicStoreSetDispatchQueue(store, queue)
        lock.lock()
        self.store = store
        lock.unlock()
    }

    /// Safe to call any number of times.
    func stop() {
        lock.lock()
        let store = self.store
        self.store = nil
        lock.unlock()
        guard let store else { return }
        SCDynamicStoreSetDispatchQueue(store, nil)
        // Drain a callback that may be running, unless we ARE that callback (a deinit during it).
        if DispatchQueue.getSpecific(key: Self.queueKey) == nil { queue.sync {} }
    }
}
