import Darwin
import Foundation
import QalmCore
import Testing
@testable import QalmSensors

struct NetworkTests {
    // MARK: VPN rule

    @Test func vpnOnlyWhenPrimaryOrScopedDefaultIsTunnel() {
        // Plenty of idle utun interfaces exist; none is primary and none holds a default route.
        #expect(!NetworkSystem.isVPN(primaryInterface: "en0", scopedDefaultInterfaces: []))
        #expect(!NetworkSystem.isVPN(primaryInterface: "en0", scopedDefaultInterfaces: ["en0"]))
        #expect(!NetworkSystem.isVPN(primaryInterface: nil, scopedDefaultInterfaces: []))
        #expect(NetworkSystem.isVPN(primaryInterface: "utun4", scopedDefaultInterfaces: []))
        #expect(NetworkSystem.isVPN(primaryInterface: "ipsec0", scopedDefaultInterfaces: []))
        #expect(NetworkSystem.isVPN(primaryInterface: "ppp0", scopedDefaultInterfaces: []))
        #expect(NetworkSystem.isVPN(primaryInterface: "en0", scopedDefaultInterfaces: ["en0", "utun2"]))
    }

    /// One routing message: a scoped IPv4 default route (dst 0.0.0.0, mask 0.0.0.0) out of interface index 17.
    static func defaultRouteMessage(flags: Int32, index: UInt16, dstLastByte: UInt8 = 0) -> [UInt8] {
        func sockaddrIn(_ a: [UInt8]) -> [UInt8] { [16, UInt8(AF_INET), 0, 0] + a + [UInt8](repeating: 0, count: 8) }
        let dst = sockaddrIn([0, 0, 0, dstLastByte])
        let gateway = sockaddrIn([10, 0, 0, 1])
        let mask: [UInt8] = [8, 0, 0, 0, 0, 0, 0, 0]
        var header = rt_msghdr()
        header.rtm_msglen = UInt16(MemoryLayout<rt_msghdr>.size + dst.count + gateway.count + mask.count)
        header.rtm_index = index
        header.rtm_flags = flags
        header.rtm_addrs = 1 | 2 | 4
        return withUnsafeBytes(of: &header) { Array($0) } + dst + gateway + mask
    }

    /// A scoped IPv6 default route (dst ::, mask ::) with the given gateway bytes.
    static func v6DefaultRouteMessage(index: UInt16, gatewayPrefix: [UInt8]) -> [UInt8] {
        func sockaddrIn6(_ prefix: [UInt8]) -> [UInt8] {
            var a = [UInt8](repeating: 0, count: 16)
            for (i, b) in prefix.enumerated() { a[i] = b }
            return [28, UInt8(AF_INET6), 0, 0, 0, 0, 0, 0] + a + [0, 0, 0, 0]
        }
        let dst = sockaddrIn6([]), gateway = sockaddrIn6(gatewayPrefix), mask = sockaddrIn6([])
        var header = rt_msghdr()
        header.rtm_msglen = UInt16(MemoryLayout<rt_msghdr>.size + dst.count + gateway.count + mask.count)
        header.rtm_index = index
        header.rtm_flags = 0x0100_0000 | 0x1 | 0x2
        header.rtm_addrs = 1 | 2 | 4
        return withUnsafeBytes(of: &header) { Array($0) } + dst + gateway + mask
    }

    @Test func linkLocalScopedDefaultsOnTunnelsAreNotAVPN() {
        // Every utun gets `default fe80::%utunN` (scoped) on a Mac with no VPN at all.
        let names: (UInt16) -> String? = { "utun\($0)" }
        let idle = Self.v6DefaultRouteMessage(index: 3, gatewayPrefix: [0xFE, 0x80])
        let real = Self.v6DefaultRouteMessage(index: 5, gatewayPrefix: [0x20, 0x01, 0x0D, 0xB8])
        let found = (idle + real).withUnsafeBytes { NetworkSystem.scopedDefaultInterfaces(inRouteDump: $0, nameForIndex: names) }
        #expect(found == ["utun5"])
    }

    @Test func scopedDefaultRoutesAreFoundByInterface() {
        let names: (UInt16) -> String? = { $0 == 17 ? "utun3" : "en0" }
        let scoped = Self.defaultRouteMessage(flags: 0x0100_0000 | 0x1 | 0x2, index: 17)
        let notScoped = Self.defaultRouteMessage(flags: 0x1 | 0x2, index: 11)
        let notDefault = Self.defaultRouteMessage(flags: 0x0100_0000, index: 12, dstLastByte: 5)
        let found = (scoped + notScoped + notDefault).withUnsafeBytes {
            NetworkSystem.scopedDefaultInterfaces(inRouteDump: $0, nameForIndex: names)
        }
        #expect(found == ["utun3"])
    }

    // MARK: if_data64 counters

    static func interfaceMessage(index: UInt16, received: UInt64, sent: UInt64) -> [UInt8] {
        var message = if_msghdr2()
        message.ifm_msglen = UInt16(MemoryLayout<if_msghdr2>.size)
        message.ifm_type = UInt8(RTM_IFINFO2)
        message.ifm_index = index
        message.ifm_data.ifi_ibytes = received
        message.ifm_data.ifi_obytes = sent
        return withUnsafeBytes(of: &message) { Array($0) }
    }

    @Test func interfaceListParsesSixtyFourBitCounters() {
        // Beyond 4 GB: the 32-bit getifaddrs counters would have wrapped.
        let big: UInt64 = 7_500_000_000
        let buffer = Self.interfaceMessage(index: 11, received: big, sent: 12_345)
            + Self.interfaceMessage(index: 4, received: 1, sent: 2)
        let parsed = buffer.withUnsafeBytes { NetworkSystem.parseInterfaceList2($0) }
        #expect(parsed[11] == NetworkSystem.Counters(received: big, sent: 12_345))
        #expect(parsed[4] == NetworkSystem.Counters(received: 1, sent: 2))
    }

    typealias C = NetworkSystem.Counters

    @Test func bitRatesFromDeltas() throws {
        let prev = (interface: "en0", counters: C(received: 1000, sent: 500), at: 10.0)
        let r = try #require(NetworkSystem.bitRates(previous: prev, interface: "en0",
                                                    current: C(received: 3000, sent: 1500), at: 12))
        #expect(r.down == 8000)   // 2000 bytes over 2 s = 1000 B/s = 8000 bit/s
        #expect(r.up == 4000)
    }

    @Test func counterResetAndInterfaceChangeGiveNoRate() {
        let prev = (interface: "en0", counters: C(received: 5000, sent: 5000), at: 10.0)
        #expect(NetworkSystem.bitRates(previous: prev, interface: "en0", current: C(received: 100, sent: 9000), at: 11) == nil)
        #expect(NetworkSystem.bitRates(previous: prev, interface: "en0", current: C(received: 9000, sent: 100), at: 11) == nil)
        #expect(NetworkSystem.bitRates(previous: prev, interface: "en1", current: C(received: 9000, sent: 9000), at: 11) == nil)
        #expect(NetworkSystem.bitRates(previous: prev, interface: "en0", current: C(received: 9000, sent: 9000), at: 10) == nil)
        #expect(NetworkSystem.bitRates(previous: nil, interface: "en0", current: C(received: 1, sent: 1), at: 11) == nil)
    }

    // MARK: Addresses

    @Test func addressPickIgnoresLinkLocalAndOtherInterfaces() {
        let all: [NetworkSystem.InterfaceAddress] = [
            .init(interface: "lo0", family: AF_INET, address: "127.0.0.1"),
            .init(interface: "en0", family: AF_INET6, address: "fe80::1%en0"),
            .init(interface: "en0", family: AF_INET, address: "192.0.2.10"),
            .init(interface: "en0", family: AF_INET6, address: "2001:db8::10"),
            .init(interface: "en1", family: AF_INET, address: "198.51.100.7"),
        ]
        let picked = NetworkSystem.pickAddresses(all, interface: "en0")
        #expect(picked.ipv4 == "192.0.2.10")
        #expect(picked.ipv6 == "2001:db8::10")
        let linkLocalOnly = NetworkSystem.pickAddresses([all[1]], interface: "en0")
        #expect(linkLocalOnly.ipv6 == nil)
    }

    @Test func routerAndDNSText() {
        #expect(NetworkAddressesProbe.router(["Router": "192.0.2.1"], nil) == "192.0.2.1")
        #expect(NetworkAddressesProbe.router(nil, nil) == nil)
        #expect(NetworkAddressesProbe.dnsText(["ServerAddresses": ["192.0.2.53", "192.0.2.54"]]) == "192.0.2.53, 192.0.2.54")
        #expect(NetworkAddressesProbe.dnsText(["ServerAddresses": [String]()]) == nil)
    }
}
