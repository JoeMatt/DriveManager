import Darwin
import Foundation
import SystemConfiguration

// Reads this Mac's network setup with the tools macOS ships, none of which needs an administrator:
// ifconfig, networksetup, netstat, scutil, socketfilterfw and systemextensionsctl. Each parser
// takes the tool's text, so the tests feed it made-up output. Nothing here changes a setting.

enum NetworkParse {
    private static func firstMatch(_ pattern: String, in s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }

    /// `ifconfig -a`: one interface per block. Names come later, from `hardwarePorts`.
    static func ifconfig(_ output: String) -> [NetInterface] {
        var out: [NetInterface] = []
        for line in output.split(separator: "\n", omittingEmptySubsequences: true).map(String.init) {
            if let first = line.first, first != "\t", first != " " {
                guard let m = firstMatch(#"^([A-Za-z0-9_.]+): flags=[0-9a-fA-F]+<([^>]*)>(?: mtu (\d+))?"#, in: line) else { continue }
                let flags = m[2].split(separator: ",").map(String.init)
                out.append(NetInterface(id: m[1], name: m[1], kind: kind(of: m[1], port: nil, pointToPoint: flags.contains("POINTOPOINT")),
                                        up: flags.contains("UP") && flags.contains("RUNNING"), mtu: Int(m[3])))
                continue
            }
            guard !out.isEmpty else { continue }
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let key = words.first else { continue }
            let i = out.count - 1
            func after(_ word: String) -> String? { words.firstIndex(of: word).flatMap { $0 + 1 < words.count ? words[$0 + 1] : nil } }
            switch key {
            case "ether":
                if words.count > 1 { out[i].mac = words[1] }
            case "inet":
                guard words.count > 1, let mask = after("netmask"), let bits = UInt32(mask.dropFirst(2), radix: 16) else { continue }
                out[i].addresses.append(NetAddress(ip: words[1], prefix: bits.nonzeroBitCount, peer: after("-->")))
            case "inet6":
                guard words.count > 1 else { continue }
                let ip = words[1].split(separator: "%").first.map(String.init) ?? words[1]
                out[i].addresses.append(NetAddress(ip: ip, prefix: after("prefixlen").flatMap { Int($0) } ?? 64, v6: true))
            case "status:":
                out[i].active = words.dropFirst().first == "active"
            case "media:":
                let rest = words.dropFirst().joined(separator: " ")
                if let m = firstMatch(#"(\d+(?:\.\d+)?)(G)?[Bb]ase-?[A-Za-z0-9]*"#, in: rest), let n = Double(m[1]) {
                    out[i].linkBps = n * (m[2] == "G" ? 1e9 : 1e6)
                    out[i].media = m[0]
                }
            case "member:":
                if words.count > 1 { out[i].members.append(words[1]) }
            default:
                break
            }
        }
        return out
    }

    static func kind(of bsd: String, port: String?, pointToPoint: Bool = false) -> NetKind {
        let stem = String(bsd.prefix { !$0.isNumber })
        switch stem {
        case "lo": return .loopback
        case "utun", "ipsec", "ppp", "tun", "tap": return .tunnel
        case "bridge": return .bridge
        case "awdl", "llw", "nan", "ap", "anpi", "gif", "stf", "pktap", "XHC": return .system
        default: break
        }
        if pointToPoint { return .tunnel }
        guard stem == "en" || port != nil else { return .other }
        let p = (port ?? "").lowercased()
        if p.contains("wi-fi") || p.contains("airport") { return .wifi }
        if p.contains("thunderbolt") { return p.contains("bridge") ? .bridge : .thunderbolt }
        return .ethernet
    }

    /// `networksetup -listallhardwareports`: BSD name to the name System Settings shows.
    static func hardwarePorts(_ output: String) -> [String: String] {
        var out: [String: String] = [:]
        var port: String?
        for line in output.split(separator: "\n").map(String.init) {
            if line.hasPrefix("Hardware Port: ") { port = String(line.dropFirst(15)) }
            else if line.hasPrefix("Device: "), let p = port { out[String(line.dropFirst(8))] = p; port = nil }
        }
        return out
    }

    struct Service: Equatable { var name: String; var device: String; var off: Bool }

    /// `networksetup -listnetworkserviceorder`: services in the order macOS prefers them.
    static func serviceOrder(_ output: String) -> [Service] {
        var out: [Service] = []
        var pending: (name: String, off: Bool)?
        for line in output.split(separator: "\n").map(String.init) {
            if let m = firstMatch(#"^\((\d+|\*)\)\s+(.+)$"#, in: line) {
                pending = (m[2], m[1] == "*")
            } else if let m = firstMatch(#"^\(Hardware Port: .*, Device: ([^)]*)\)"#, in: line), let p = pending {
                if !m[1].isEmpty { out.append(Service(name: p.name, device: m[1], off: p.off)) }
                pending = nil
            }
        }
        return out
    }

    /// `netstat -rn`: network and default routes. Routes to single hosts are the kernel's cache
    /// of neighbours, not settings, and are left out, as is IPv6 link-local and multicast noise.
    static func routes(_ output: String) -> [NetRoute] {
        var out: [NetRoute] = []
        var v6 = false
        for line in output.split(separator: "\n").map(String.init) {
            if line.hasPrefix("Internet6") { v6 = true; continue }
            if line.hasPrefix("Internet") { v6 = false; continue }
            let w = line.split(separator: " ").map(String.init)
            guard w.count >= 4, w[0] != "Destination" else { continue }
            let route = NetRoute(destination: w[0], gateway: w[1], flags: w[2], interface: w[3], v6: v6)
            if route.flags.contains("H") && !route.isDefault { continue }
            if v6 && !route.isDefault && (w[0].lowercased().hasPrefix("fe80") || w[0].lowercased().hasPrefix("ff")) { continue }
            if v6 && route.isDefault && w[1].lowercased().hasPrefix("fe80::%utun") { continue }
            out.append(route)
        }
        return out
    }

    /// `scutil --dns`: the name servers used on each interface.
    static func dns(_ output: String) -> [String: [String]] {
        var out: [String: [String]] = [:]
        var servers: [String] = []
        func close(_ interface: String?) {
            if let interface { for s in servers where !(out[interface] ?? []).contains(s) { out[interface, default: []].append(s) } }
            servers = []
        }
        var interface: String?
        for raw in output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("resolver #") || line.isEmpty { close(interface); interface = nil; continue }
            if line.hasPrefix("nameserver["), let v = line.split(separator: ":", maxSplits: 1).last {
                servers.append(v.trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix("if_index"), let m = firstMatch(#"\(([^)]+)\)"#, in: line) {
                interface = m[1]
            }
        }
        close(interface)
        return out
    }

    /// `netstat -ib`: bytes in and out since the Mac started, per interface.
    static func counters(_ output: String) -> [String: (rx: UInt64, tx: UInt64)] {
        var out: [String: (rx: UInt64, tx: UInt64)] = [:]
        for line in output.split(separator: "\n").map(String.init) {
            let w = line.split(separator: " ").map(String.init)
            guard w.count >= 9, w[2].hasPrefix("<Link#"), let rx = UInt64(w[w.count - 5]), let tx = UInt64(w[w.count - 2]) else { continue }
            out[w[0].trimmingCharacters(in: CharacterSet(charactersIn: "*"))] = (rx, tx)
        }
        return out
    }

    /// `scutil --nc list`: VPNs set up on this Mac.
    static func vpns(_ output: String) -> [NetVPN] {
        output.split(separator: "\n").map(String.init).compactMap { line in
            guard let m = firstMatch(#"^(\*)?\s*\(([^)]*)\)\s+([0-9A-Fa-f-]{36})\s+.*"([^"]*)"\s*(?:\[([^\]]*)\])?"#, in: line) else { return nil }
            let type = m[5].split(separator: ":").last.map(String.init) ?? m[5]
            return NetVPN(id: m[3], name: m[4], type: type.isEmpty ? "VPN" : type, state: m[2], enabled: m[1] == "*")
        }
    }

    /// `socketfilterfw --getglobalstate --getstealthmode --getblockall`.
    static func firewall(_ output: String) -> NetFirewall {
        var f = NetFirewall()
        for line in output.lowercased().split(separator: "\n").map(String.init) {
            let on = line.contains("enabled") && !line.contains("disabled") || line.contains("state = 1") || line.contains("state = 2") || line.hasSuffix(" on")
            if line.contains("stealth") { f.stealth = on }
            else if line.contains("block all") { f.blockAll = on }
            else if line.hasPrefix("firewall is") { f.on = on }
        }
        return f
    }

    /// `systemextensionsctl list`: network extensions other apps installed.
    static func filters(_ output: String) -> [NetFilter] {
        var out: [NetFilter] = []
        var inNetwork = false
        for line in output.split(separator: "\n").map(String.init) {
            if line.hasPrefix("---") { inNetwork = line.contains("network_extension"); continue }
            guard inNetwork else { continue }
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 6, cols[2] != "teamID" else { continue }
            let bundle = cols[3].split(separator: " ").first.map(String.init) ?? cols[3]
            out.append(NetFilter(id: bundle, name: cols[4], active: cols[1] == "*" && cols[5].contains("activated enabled")))
        }
        return out
    }

    /// The first line of `networksetup -getinfo <service>`.
    static func method(_ output: String) -> String? {
        guard let first = output.split(separator: "\n").first.map(String.init) else { return nil }
        if first.hasPrefix("DHCP Configuration") { return "DHCP" }
        if first.hasPrefix("Manually Using DHCP") { return "DHCP, manual address" }
        if first.hasPrefix("Manual Configuration") { return "Manual" }
        if first.hasPrefix("BOOTP") { return "BootP" }
        return nil
    }

    /// Puts the separate readings together into one picture.
    static func assemble(hostName: String, ifconfig: String, ports: String, order: String, routes: String, dns: String, counters: String,
                         owners: [String: Int] = [:], vpns: String, firewall: String, filters: String,
                         methods: [String: String] = [:], process: (Int) -> (name: String, system: Bool)? = { _ in nil }) -> NetworkSnapshot {
        var interfaces = self.ifconfig(ifconfig)
        let portNames = hardwarePorts(ports)
        let services = serviceOrder(order)
        let allRoutes = self.routes(routes)
        let servers = self.dns(dns)
        let bytes = self.counters(counters)
        let pids = owners
        let defaults = allRoutes.filter { $0.isDefault && !$0.v6 }
        let primary = defaults.first { !$0.scoped }?.interface
        for i in interfaces.indices {
            let id = interfaces[i].id
            if let port = portNames[id] {
                interfaces[i].name = port
                interfaces[i].kind = kind(of: id, port: port)
            }
            if let n = services.firstIndex(where: { $0.device == id }) {
                interfaces[i].order = n + 1
                interfaces[i].name = services[n].name
                interfaces[i].serviceOff = services[n].off
                interfaces[i].method = methods[services[n].name]
            }
            interfaces[i].router = defaults.first { $0.interface == id }?.gateway
            interfaces[i].primary = id == primary
            interfaces[i].dns = servers[id] ?? []
            if let b = bytes[id] { interfaces[i].rxBytes = b.rx; interfaces[i].txBytes = b.tx }
            if let pid = pids[id] {
                interfaces[i].ownerPID = pid
                if let p = process(pid) { interfaces[i].owner = p.name; interfaces[i].ownerIsSystem = p.system }
            }
        }
        var wall = self.firewall(firewall)
        wall.filters = self.filters(filters)
        return NetworkSnapshot(hostName: hostName, interfaces: interfaces, vpns: self.vpns(vpns), firewall: wall, routes: allRoutes)
    }
}

enum NetworkScanner {
    private static func run(_ path: String, _ args: [String]) -> String {
        // Lossy on purpose: netstat cuts process names at 16 bytes, which can split a character.
        Shell.run(path, args).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// The program behind a process id: the app's name when it is inside an app, and whether it
    /// ships with macOS. Works for other users' processes without an administrator.
    static func process(_ pid: Int) -> (name: String, system: Bool)? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(Int32(pid), &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(cString: buffer)
        let system = ["/System/", "/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/sbin/"].contains { path.hasPrefix($0) }
        if let app = path.components(separatedBy: "/").first(where: { $0.hasSuffix(".app") }) {
            return (String(app.dropLast(4)), system)
        }
        return ((path as NSString).lastPathComponent, system)
    }

    /// Which process holds each tunnel open, for the processes this user may look into: its own.
    /// A tunnel held by a system service or another user is left out, and shows as "not known".
    /// (netstat lists them all in Terminal, but macOS gives it nothing when an app runs it.)
    static func tunnelOwners() -> [String: Int] {
        var out: [String: Int] = [:]
        var pids = [pid_t](repeating: 0, count: 8192)
        let bytes = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard bytes > 0 else { return out }
        for pid in pids.prefix(Int(bytes)) where pid > 0 {
            let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard size > 0 else { continue }
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.size)
            let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, size)
            guard used > 0 else { continue }
            for fd in fds.prefix(Int(used) / MemoryLayout<proc_fdinfo>.size) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
                var info = socket_fdinfo()
                let got = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, Int32(MemoryLayout<socket_fdinfo>.size))
                guard got == Int32(MemoryLayout<socket_fdinfo>.size), info.psi.soi_kind == Int32(SOCKINFO_KERN_CTL) else { continue }
                let ctl = info.psi.soi_proto.pri_kern_ctl
                let name = withUnsafeBytes(of: ctl.kcsi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                let stem = name == "com.apple.net.utun_control" ? "utun" : name == "com.apple.net.ipsec_control" ? "ipsec" : nil
                // A tunnel's control socket has the unit number of its interface plus one.
                if let stem, ctl.kcsi_unit > 0 { out["\(stem)\(ctl.kcsi_unit - 1)"] = Int(pid) }
            }
        }
        return out
    }

    /// Blocks while the tools run (well under a second). Call it off the main thread.
    static func scan() -> NetworkSnapshot {
        let order = run("/usr/sbin/networksetup", ["-listnetworkserviceorder"])
        var methods: [String: String] = [:]
        for s in NetworkParse.serviceOrder(order) where !s.off {
            methods[s.name] = NetworkParse.method(run("/usr/sbin/networksetup", ["-getinfo", s.name]))
        }
        let fw = "/usr/libexec/ApplicationFirewall/socketfilterfw"
        return NetworkParse.assemble(
            hostName: (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "This Mac",
            ifconfig: run("/sbin/ifconfig", ["-a"]),
            ports: run("/usr/sbin/networksetup", ["-listallhardwareports"]),
            order: order,
            routes: run("/usr/sbin/netstat", ["-rn"]),
            dns: run("/usr/sbin/scutil", ["--dns"]),
            counters: run("/usr/sbin/netstat", ["-ib"]),
            owners: tunnelOwners(),
            vpns: run("/usr/sbin/scutil", ["--nc", "list"]),
            firewall: run(fw, ["--getglobalstate"]) + run(fw, ["--getstealthmode"]) + run(fw, ["--getblockall"]),
            filters: run("/usr/bin/systemextensionsctl", ["list"]),
            methods: methods, process: process)
    }

    /// `DriveManager --network`: what the scan found, as text. Addresses are this Mac's own, so
    /// mind where the output is pasted.
    static func report(_ s: NetworkSnapshot) -> String {
        var lines = ["\(s.hostName) · firewall: \(s.firewall.summary)"]
        func line(_ i: NetInterface) -> String {
            let parts: [String?] = [i.id, i.name == i.id ? nil : i.name, i.kind.label, fmtLink(i.linkBps), i.routable.map { "\($0.ip)/\($0.prefix)" }.joined(separator: " "),
                                    i.router.map { "router \($0)" }, i.primary ? "primary" : nil, i.owner.map { "held by \($0)" }]
            return "  " + parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
        lines.append("Connected:"); lines += s.links.map(line)
        if !s.tunnels.isEmpty { lines.append("Tunnels:"); lines += s.tunnels.map(line) }
        if !s.systemTunnels.isEmpty { lines.append("Link-local tunnels (how macOS's own look): " + s.systemTunnels.map { $0.id + ($0.owner.map { " (\($0))" } ?? "") }.joined(separator: ", ")) }
        if !s.idle.isEmpty { lines.append("Not connected: " + s.idle.map(\.name).joined(separator: ", ")) }
        for v in s.vpns { lines.append("VPN \(v.name): \(v.type), \(v.state)") }
        for f in s.firewall.filters { lines.append("Network extension \(f.name): \(f.active ? "active" : "not active")") }
        for f in s.findings { lines.append("▲ \(f.title). \(f.detail)") }
        return lines.joined(separator: "\n")
    }
}
