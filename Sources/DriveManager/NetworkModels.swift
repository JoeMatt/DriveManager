import Foundation

// What this Mac's network looks like: its interfaces, the tunnels and firewall in front of them,
// and where each one leads. Everything here is read, never changed. The types are Codable so a
// paired Mac can be sent the same picture later.

struct NetAddress: Codable, Hashable {
    var ip: String
    var prefix: Int
    var v6 = false
    /// The far end of a point-to-point link (a tunnel), when it has one.
    var peer: String? = nil

    var linkLocal: Bool { v6 ? ip.lowercased().hasPrefix("fe80") : ip.hasPrefix("169.254.") }
    var loopback: Bool { v6 ? ip == "::1" : ip.hasPrefix("127.") }

    /// The IPv4 network this address is on, such as 192.0.2.0/24. Nil for IPv6 and for a
    /// point-to-point address, which is on no shared network.
    var subnet: String? {
        guard !v6, peer == nil, (1...30).contains(prefix), let value = IPv4.value(ip) else { return nil }
        return IPv4.text(value & IPv4.mask(prefix)) + "/\(prefix)"
    }
}

enum IPv4 {
    static func value(_ text: String) -> UInt32? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var out: UInt32 = 0
        for p in parts { guard let n = UInt8(p) else { return nil }; out = out << 8 | UInt32(n) }
        return out
    }
    static func text(_ value: UInt32) -> String {
        [24, 16, 8, 0].map { String(value >> UInt32($0) & 0xff) }.joined(separator: ".")
    }
    static func mask(_ prefix: Int) -> UInt32 { prefix <= 0 ? 0 : ~UInt32(0) << UInt32(32 - min(32, prefix)) }
}

enum NetKind: String, Codable {
    case ethernet, wifi, thunderbolt, bridge, tunnel, loopback
    /// Interfaces macOS runs for itself: AirDrop, Continuity, hotspot and the like.
    case system
    case other

    var label: String {
        switch self {
        case .ethernet: "Ethernet"
        case .wifi: "Wi-Fi"
        case .thunderbolt: "Thunderbolt"
        case .bridge: "Bridge"
        case .tunnel: "Tunnel"
        case .loopback: "Loopback"
        case .system: "System"
        case .other: "Other"
        }
    }
    var symbol: String {
        switch self {
        case .ethernet: "cable.connector"
        case .wifi: "wifi"
        case .thunderbolt: "bolt.horizontal"
        case .bridge: "point.3.connected.trianglepath.dotted"
        case .tunnel: "lock.shield"
        case .loopback: "arrow.triangle.2.circlepath"
        case .system, .other: "dot.radiowaves.left.and.right"
        }
    }
}

extension NetKind {
    /// A kind this version does not know (sent by a newer one) is shown as "other", not refused.
    init(from decoder: Decoder) throws {
        self = NetKind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
    }
}

struct NetInterface: Codable, Hashable, Identifiable {
    var id: String                 // BSD name: en0, utun3
    /// What macOS calls it in System Settings (Ethernet, Wi-Fi), or the BSD name when it has no name there.
    var name: String
    var kind: NetKind
    var mac: String? = nil
    var up = false
    /// Carrier: a cable is in or the radio is joined. Nil when the interface does not say (tunnels).
    var active: Bool? = nil
    var mtu: Int? = nil
    var linkBps: Double? = nil
    var media: String? = nil
    var addresses: [NetAddress] = []
    var members: [String] = []     // a bridge's member interfaces
    /// Place in the service order, 1 first. Nil when it is not a network service.
    var order: Int? = nil
    var serviceOff = false         // turned off in System Settings
    var method: String? = nil      // DHCP, Manual…
    var router: String? = nil
    /// True on the interface that carries traffic with no more specific route.
    var primary = false
    var dns: [String] = []
    var rxBytes: UInt64? = nil
    var txBytes: UInt64? = nil
    /// For a tunnel: the program that holds it open, its process id, and whether it is part of
    /// macOS. All nil when a system service or another user holds it, which this user cannot see.
    var owner: String? = nil
    var ownerPID: Int? = nil
    var ownerIsSystem: Bool? = nil

    var v4: [NetAddress] { addresses.filter { !$0.v6 } }
    /// Addresses another machine could reach: not loopback, not link-local.
    var routable: [NetAddress] { addresses.filter { !$0.linkLocal && !$0.loopback } }
    var subnets: [String] { v4.compactMap(\.subnet) }
    var physical: Bool { [.ethernet, .wifi, .thunderbolt, .bridge].contains(kind) }
    /// Carrying traffic now: up, linked, and holding an address.
    var connected: Bool { up && active != false && !addresses.filter({ !$0.loopback }).isEmpty && (kind != .tunnel || !routable.isEmpty || ownerIsSystem == false) }
}

/// A VPN set up in System Settings or by a VPN app (what `scutil --nc list` shows).
struct NetVPN: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var type: String               // IPSec, L2TP, or the VPN app's bundle id
    var state: String              // Connected, Disconnected…
    var enabled = true
    var connected: Bool { state.caseInsensitiveCompare("Connected") == .orderedSame }
}

struct NetFilter: Codable, Hashable, Identifiable {
    var id: String                 // bundle id
    var name: String
    var active: Bool
}

struct NetFirewall: Codable, Hashable {
    /// The macOS application firewall. Nil when it could not be read.
    var on: Bool? = nil
    var stealth: Bool? = nil
    var blockAll: Bool? = nil
    /// Network extensions installed by other apps (content filters, VPNs, DNS proxies).
    var filters: [NetFilter] = []
    /// The packet filter (pf) can only be read by an administrator, so its state is not known here.
    var packetFilterReadable = false

    var summary: String {
        guard let on else { return "State not readable" }
        if !on { return "Off" }
        return blockAll == true ? "On · blocks all incoming" : stealth == true ? "On · stealth" : "On"
    }
}

struct NetRoute: Codable, Hashable, Identifiable {
    var destination: String
    var gateway: String
    var flags: String
    var interface: String
    var v6 = false
    var id: String { "\(v6 ? 6 : 4)|\(destination)|\(gateway)|\(interface)" }
    var isDefault: Bool { destination == "default" }
    /// Bound to its interface: used only by traffic already sent out that way.
    var scoped: Bool { flags.contains("I") }
}

/// Something about the network worth a line at the top, in plain words.
struct NetFinding: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var detail: String
    var serious = false
    var interfaces: [String] = []
}

struct NetworkSnapshot: Codable, Hashable {
    var hostName = ""
    var interfaces: [NetInterface] = []
    var vpns: [NetVPN] = []
    var firewall = NetFirewall()
    var routes: [NetRoute] = []
    var scannedAt = Date()

    func interface(_ id: String) -> NetInterface? { interfaces.first { $0.id == id } }

    /// Physical interfaces that are carrying traffic, in service order.
    var links: [NetInterface] {
        interfaces.filter { $0.physical && $0.connected }.sorted { ($0.order ?? 99, $0.id) < ($1.order ?? 99, $1.id) }
    }
    /// Tunnels worth showing: any that a program other than macOS is seen to hold, or that has
    /// an address beyond link-local. The rest have only link-local addresses, which is how the
    /// ones macOS keeps for itself (iCloud, Continuity) look.
    var tunnels: [NetInterface] {
        interfaces.filter { $0.kind == .tunnel && $0.up && ($0.ownerIsSystem == false || !$0.routable.isEmpty) }
    }
    var systemTunnels: [NetInterface] {
        let shown = Set(tunnels.map(\.id))
        return interfaces.filter { $0.kind == .tunnel && $0.up && !shown.contains($0.id) }
    }
    /// Physical ports and services with nothing on them now.
    var idle: [NetInterface] {
        let inBridge = Set(interfaces.flatMap(\.members))
        return interfaces.filter { $0.physical && !$0.connected && ($0.order != nil || !inBridge.contains($0.id)) }
            .sorted { ($0.order ?? 99, $0.id) < ($1.order ?? 99, $1.id) }
    }
    var primary: NetInterface? { interfaces.first(where: \.primary) }

    var findings: [NetFinding] {
        var out: [NetFinding] = []
        // Two links on one network: the Mac answers on both, which confuses Bonjour names and
        // makes it a matter of luck which one a connection uses.
        var bySubnet: [String: [NetInterface]] = [:]
        for i in links { for s in Set(i.subnets) { bySubnet[s, default: []].append(i) } }
        for (subnet, group) in bySubnet.sorted(by: { $0.key < $1.key }) where group.count > 1 {
            let names = group.map(\.name)
            out.append(NetFinding(
                id: "same-network:" + subnet,
                title: "\(names.joined(separator: " and ")) are on the same network",
                detail: "Both are connected to \(subnet). Other machines can reach this Mac at either address, and macOS announces its name on both, which can make the name change (for example to \"\(hostName.isEmpty ? "name" : hostName)-2\"). \(group.first(where: \.primary)?.name ?? names[0]) carries the traffic; turning the other off, or putting it on another network, settles it.",
                interfaces: group.map(\.id)))
        }
        // Only for a service macOS expects an address on; a plugged-in iPhone or iPad also shows
        // up as a link with a self-assigned address, and that is how it is meant to be.
        for i in links where i.order != nil && i.v4.contains(where: \.linkLocal) && i.v4.allSatisfy(\.linkLocal) {
            out.append(NetFinding(id: "self-assigned:" + i.id, title: "\(i.name) has a self-assigned address",
                                  detail: "It is connected, but no DHCP server gave it an address, so it reaches only machines on the same cable or Wi-Fi network.",
                                  interfaces: [i.id]))
        }
        if firewall.on == false {
            out.append(NetFinding(id: "firewall-off", title: "The macOS firewall is off",
                                  detail: "Any app that listens for connections can be reached from every network this Mac is on.", serious: true))
        }
        if let p = primary, p.kind == .tunnel {
            out.append(NetFinding(id: "default-tunnel:" + p.id, title: "All traffic goes through \(p.owner ?? p.name)",
                                  detail: "The default route points into the tunnel \(p.id), so everything without a more specific route leaves through it.",
                                  interfaces: [p.id]))
        }
        return out
    }
}

func fmtCount(_ bytes: UInt64?) -> String? {
    guard let bytes else { return nil }
    let d = Double(bytes)
    if d >= 1e12 { return String(format: "%.1f TB", d / 1e12) }
    if d >= 1e9 { return String(format: "%.1f GB", d / 1e9) }
    if d >= 1e6 { return String(format: "%.0f MB", d / 1e6) }
    return String(format: "%.0f kB", d / 1e3)
}

extension NetworkSnapshot {
    /// A made-up network for screenshots and tests. Addresses are from the ranges set aside for
    /// documentation (RFC 5737), so nothing here is anyone's real network.
    static let sample: NetworkSnapshot = {
        var s = NetworkSnapshot(hostName: "office-mac")
        s.interfaces = [
            NetInterface(id: "en0", name: "Ethernet", kind: .ethernet, mac: "02:00:00:00:00:01", up: true, active: true, mtu: 1500, linkBps: 1e9,
                         media: "1000baseT", addresses: [NetAddress(ip: "192.0.2.20", prefix: 24), NetAddress(ip: "fe80::1", prefix: 64, v6: true)],
                         order: 1, method: "DHCP", router: "192.0.2.1", primary: true, dns: ["192.0.2.1"], rxBytes: 48_200_000_000, txBytes: 9_100_000_000),
            NetInterface(id: "en1", name: "Wi-Fi", kind: .wifi, mac: "02:00:00:00:00:02", up: true, active: true, mtu: 1500,
                         addresses: [NetAddress(ip: "192.0.2.31", prefix: 24)], order: 2, method: "DHCP", router: "192.0.2.1", dns: ["192.0.2.1"],
                         rxBytes: 310_000_000, txBytes: 88_000_000),
            NetInterface(id: "utun4", name: "utun4", kind: .tunnel, up: true, mtu: 1280,
                         addresses: [NetAddress(ip: "198.51.100.7", prefix: 32, peer: "198.51.100.7")], rxBytes: 1_200_000_000, txBytes: 640_000_000,
                         owner: "Example VPN", ownerPID: 812, ownerIsSystem: false),
            NetInterface(id: "utun0", name: "utun0", kind: .tunnel, up: true, mtu: 1500, addresses: [NetAddress(ip: "fe80::2", prefix: 64, v6: true)],
                         owner: "nehelper", ownerPID: 540, ownerIsSystem: true),
            NetInterface(id: "utun1", name: "utun1", kind: .tunnel, up: true, mtu: 1500, addresses: [NetAddress(ip: "fe80::3", prefix: 64, v6: true)],
                         owner: "identityservicesd", ownerPID: 858, ownerIsSystem: true),
            NetInterface(id: "bridge0", name: "Thunderbolt Bridge", kind: .bridge, up: true, active: false, mtu: 9000, members: ["en2", "en3"], order: 3, method: "DHCP"),
            NetInterface(id: "en2", name: "Thunderbolt 1", kind: .thunderbolt, up: true, active: false, mtu: 9000),
            NetInterface(id: "en3", name: "Thunderbolt 2", kind: .thunderbolt, up: true, active: false, mtu: 9000),
            NetInterface(id: "en8", name: "USB 10/100/1000 LAN", kind: .ethernet, up: true, active: false, mtu: 1500, order: 4, method: "DHCP"),
            NetInterface(id: "lo0", name: "lo0", kind: .loopback, up: true, mtu: 16384, addresses: [NetAddress(ip: "127.0.0.1", prefix: 8)])
        ]
        s.vpns = [NetVPN(id: "sample-vpn", name: "Office", type: "IKEv2", state: "Disconnected")]
        s.firewall = NetFirewall(on: true, stealth: false, blockAll: false, filters: [NetFilter(id: "com.example.filter", name: "Example Filter", active: true)])
        s.routes = [
            NetRoute(destination: "default", gateway: "192.0.2.1", flags: "UGScg", interface: "en0"),
            NetRoute(destination: "default", gateway: "192.0.2.1", flags: "UGScIg", interface: "en1"),
            NetRoute(destination: "192.0.2", gateway: "link#21", flags: "UCS", interface: "en0"),
            NetRoute(destination: "192.0.2", gateway: "link#18", flags: "UCSI", interface: "en1"),
            NetRoute(destination: "198.51.100.0/24", gateway: "198.51.100.7", flags: "UGSc", interface: "utun4")
        ]
        return s
    }()
}
