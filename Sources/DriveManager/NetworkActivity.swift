import Darwin
import Foundation

// Which programs have sockets open: what they listen on, what they are connected to, and how
// much they have sent and received. Read by sampling `nettop`, which macOS lets any user run and
// which lists every process, system services included. Sampling means a connection that opens
// and closes between two samples is never seen; a complete record needs a Network Extension
// content filter, which this app does not have.

/// Who can reach a listening port.
enum NetReach: String, Codable {
    case anyNetwork    // bound to every address: reachable from each network the Mac is on
    case oneAddress    // bound to one of the Mac's addresses
    case thisMac       // bound to loopback: only programs on this Mac

    var label: String {
        switch self {
        case .anyNetwork: "any network"
        case .oneAddress: "one address"
        case .thisMac: "this Mac only"
        }
    }
}

struct NetSocket: Codable, Hashable {
    var proto: String              // tcp, udp, quic
    var v6 = false
    var local: String              // "*" when bound to every address
    var localPort: Int? = nil
    var remote: String? = nil      // nil when not connected to anything
    var remotePort: Int? = nil
    var interface: String? = nil
    var state: String? = nil       // Listen, Established… (TCP only)
    var rx: UInt64 = 0
    var tx: UInt64 = 0

    var connected: Bool { remote != nil }
    /// Waiting for others to connect. TCP says so itself. UDP has no such state, so a UDP socket
    /// bound to a port below the range macOS hands out for outgoing traffic counts as open.
    var listening: Bool {
        guard !connected, let port = localPort else { return false }
        return proto == "tcp" ? state == "Listen" : port < 49152
    }
    var reach: NetReach {
        if local == "*" { return .anyNetwork }
        return local.hasPrefix("127.") || local == "::1" ? .thisMac : .oneAddress
    }
    /// Stays the same for as long as the socket lives, so two samples can be compared.
    var key: String { "\(proto)\(v6 ? 6 : 4) \(local):\(localPort ?? 0)>\(remote ?? "*"):\(remotePort ?? 0)" }
}

/// One listening port of an app, with its IPv4 and IPv6 sockets counted once.
struct NetPort: Codable, Hashable, Identifiable {
    var proto: String
    var port: Int
    var reach: NetReach
    var id: String { "\(proto)/\(port)/\(reach.rawValue)" }
    var service: String? { NetPort.names[port] }
    var label: String { "\(port)" + (proto == "tcp" ? "" : " " + proto.uppercased()) + (service.map { " " + $0 } ?? "") }

    /// Ports worth a name. Not a registry: the ones a Mac on a home or studio network shows.
    static let names: [Int: String] = [
        22: "SSH", 53: "DNS", 67: "DHCP", 68: "DHCP", 80: "HTTP", 88: "Kerberos", 123: "Time", 137: "NetBIOS", 138: "NetBIOS", 139: "NetBIOS",
        443: "HTTPS", 445: "File Sharing", 500: "VPN (IKE)", 548: "AFP", 631: "Printing", 2049: "NFS", 3283: "Remote Desktop",
        3689: "Media Sharing", 4500: "VPN (IPsec)", 5000: "AirPlay", 5353: "Bonjour", 5900: "Screen Sharing", 7000: "AirPlay", 8080: "HTTP"
    ]
}

struct NetProcess: Codable, Hashable, Identifiable {
    var pid: Int
    var name: String               // the app's name when it is inside an app, else the program's
    var path: String? = nil
    var system = false             // ships with macOS
    var rx: UInt64 = 0
    var tx: UInt64 = 0
    var sockets: [NetSocket] = []
    var id: Int { pid }
}

/// Every process of one program, taken together: seven helpers of one app are one row.
struct NetApp: Hashable, Identifiable {
    var name: String
    var path: String?
    var system: Bool
    var pids: [Int]
    var rx: UInt64
    var tx: UInt64
    var sockets: [NetSocket]
    var id: String { name }

    var ports: [NetPort] {
        var seen = Set<NetPort>(), out: [NetPort] = []
        for s in sockets where s.listening {
            let p = NetPort(proto: s.proto, port: s.localPort ?? 0, reach: s.reach)
            if seen.insert(p).inserted { out.append(p) }
        }
        return out.sorted { ($0.reach == .thisMac ? 1 : 0, $0.port, $0.proto) < ($1.reach == .thisMac ? 1 : 0, $1.port, $1.proto) }
    }
    var connections: [NetSocket] { sockets.filter(\.connected) }
    /// Ports another machine could connect to.
    var openPorts: [NetPort] { ports.filter { $0.reach != .thisMac } }
}

struct NetActivity: Codable, Hashable {
    var processes: [NetProcess] = []
    var sampledAt = Date()

    /// Programs with at least one socket, the ones other machines can reach first, then by traffic.
    var apps: [NetApp] {
        var byName: [String: NetApp] = [:]
        for p in processes where !p.sockets.isEmpty {
            if var a = byName[p.name] {
                a.pids.append(p.pid); a.rx += p.rx; a.tx += p.tx; a.sockets += p.sockets
                byName[p.name] = a
            } else {
                byName[p.name] = NetApp(name: p.name, path: p.path, system: p.system, pids: [p.pid], rx: p.rx, tx: p.tx, sockets: p.sockets)
            }
        }
        return byName.values.sorted {
            ($1.openPorts.isEmpty ? 0 : 1, $1.rx + $1.tx, $0.name.lowercased()) < ($0.openPorts.isEmpty ? 0 : 1, $0.rx + $0.tx, $1.name.lowercased())
        }
    }
    var socketCount: Int { processes.reduce(0) { $0 + $1.sockets.count } }
    var connectionCount: Int { processes.reduce(0) { $0 + $1.sockets.filter(\.connected).count } }
}

/// One line of the traffic log: something that changed between two samples.
struct NetEvent: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case opened, closed, listening, stopped }
    var id: Int
    var at: Date
    var kind: Kind
    var app: String
    var pid: Int
    var text: String
}

enum NetworkActivityParse {
    /// "192.0.2.5:443" (IPv4) or "2001:db8::5.443" (IPv6, port after the last dot); "*" is any.
    static func endpoint(_ text: String, v6: Bool) -> (address: String, port: Int?) {
        guard let cut = text.lastIndex(of: v6 ? "." : ":") else { return (text, nil) }
        var address = String(text[..<cut])
        if let scope = address.firstIndex(of: "%") { address = String(address[..<scope]) }
        let port = String(text[text.index(after: cut)...])
        return (address.isEmpty ? "*" : address, Int(port))
    }

    /// `nettop -L 1 -x -n`: a row per process, each followed by a row per socket.
    static func nettop(_ output: String, process: (Int) -> (name: String, path: String?, system: Bool)? = { _ in nil }) -> [NetProcess] {
        var out: [NetProcess] = []
        for line in output.split(separator: "\n").map(String.init) {
            let c = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard c.count >= 6, c[0] != "time" else { continue }
            let what = c[1]
            if let space = what.firstIndex(of: " "), what.contains("<->"), let family = what[..<space].last, family == "4" || family == "6" {
                guard !out.isEmpty else { continue }
                let v6 = family == "6"
                let ends = String(what[what.index(after: space)...]).components(separatedBy: "<->")
                guard ends.count == 2 else { continue }
                let local = endpoint(ends[0], v6: v6), remote = endpoint(ends[1], v6: v6)
                var s = NetSocket(proto: String(what[..<space].dropLast()), v6: v6, local: local.address, localPort: local.port)
                if remote.address != "*" { s.remote = remote.address; s.remotePort = remote.port }
                s.interface = c[2].isEmpty ? nil : c[2]
                s.state = c[3].isEmpty ? nil : c[3]
                s.rx = UInt64(c[4]) ?? 0
                s.tx = UInt64(c[5]) ?? 0
                out[out.count - 1].sockets.append(s)
            } else if let dot = what.lastIndex(of: "."), let pid = Int(what[what.index(after: dot)...]) {
                let found = process(pid)
                out.append(NetProcess(pid: pid, name: found?.name ?? String(what[..<dot]), path: found?.path, system: found?.system ?? false,
                                      rx: UInt64(c[4]) ?? 0, tx: UInt64(c[5]) ?? 0))
            }
        }
        return out
    }

    /// What changed from one sample to the next, as log lines numbered from `next`.
    static func events(from old: NetActivity, to new: NetActivity, next: Int) -> [NetEvent] {
        var out: [NetEvent] = []
        var id = next
        func add(_ kind: NetEvent.Kind, _ p: NetProcess, _ text: String) {
            out.append(NetEvent(id: id, at: new.sampledAt, kind: kind, app: p.name, pid: p.pid, text: text)); id += 1
        }
        func describe(_ s: NetSocket) -> String {
            if s.connected { return "\(s.proto.uppercased()) \(s.remote ?? "?"):\(s.remotePort ?? 0)" + (s.interface.map { " over \($0)" } ?? "") }
            return "port \(NetPort(proto: s.proto, port: s.localPort ?? 0, reach: s.reach).label), \(s.reach.label)"
        }
        let before = Dictionary(old.processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        let after = Dictionary(new.processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        for p in new.processes {
            let had = Dictionary((before[p.pid]?.sockets ?? []).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            var seen = Set<String>()
            for s in p.sockets where (s.connected || s.listening) && had[s.key] == nil && seen.insert(s.key).inserted {
                add(s.connected ? .opened : .listening, p, describe(s))
            }
        }
        for p in old.processes {
            let has = Set((after[p.pid]?.sockets ?? []).map(\.key))
            var seen = Set<String>()
            for s in p.sockets where (s.connected || s.listening) && !has.contains(s.key) && seen.insert(s.key).inserted {
                let totals = s.connected ? " · \(fmtCount(s.rx) ?? "0") in, \(fmtCount(s.tx) ?? "0") out" : ""
                add(s.connected ? .closed : .stopped, p, describe(s) + totals)
            }
        }
        return out
    }
}

enum NetworkActivityScanner {
    static func process(_ pid: Int) -> (name: String, path: String?, system: Bool)? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(Int32(pid), &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(cString: buffer)
        let system = ["/System/", "/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
        let parts = path.components(separatedBy: "/")
        // The outermost app: a helper deep inside an app counts as that app.
        if let i = parts.firstIndex(where: { $0.hasSuffix(".app") }) {
            return (String(parts[i].dropLast(4)), parts[...i].joined(separator: "/"), system)
        }
        return ((path as NSString).lastPathComponent, path, system)
    }

    /// Blocks for about a third of a second. Call it off the main thread.
    static func sample() -> NetActivity {
        let text = Shell.run("/usr/bin/nettop", ["-L", "1", "-x", "-n"]).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return NetActivity(processes: NetworkActivityParse.nettop(text, process: process))
    }

    /// `DriveManager --network-apps`: what is listening and connected, as text.
    static func report(_ a: NetActivity) -> String {
        var lines = ["\(a.apps.count) programs · \(a.socketCount) sockets · \(a.connectionCount) connections"]
        for app in a.apps {
            let ports = app.ports.map { "\($0.label) (\($0.reach.label))" }.joined(separator: ", ")
            lines.append("\(app.name)\(app.pids.count > 1 ? " ×\(app.pids.count)" : "") · \(app.sockets.count) sockets · \(app.connections.count) connected · \(fmtCount(app.rx) ?? "0") in, \(fmtCount(app.tx) ?? "0") out"
                         + (ports.isEmpty ? "" : "\n    listening: " + ports))
        }
        return lines.joined(separator: "\n")
    }
}

extension NetActivity {
    /// Made-up programs and addresses (documentation ranges), for screenshots and tests.
    static let sample: NetActivity = {
        func listen(_ port: Int, _ local: String = "*", udp: Bool = false) -> NetSocket {
            NetSocket(proto: udp ? "udp" : "tcp", local: local, localPort: port, state: udp ? nil : "Listen")
        }
        func link(_ remote: String, _ port: Int, _ rx: UInt64, _ tx: UInt64, on interface: String = "en0") -> NetSocket {
            NetSocket(proto: "tcp", local: "192.0.2.20", localPort: 50000 + port % 1000, remote: remote, remotePort: port, interface: interface, state: "Established", rx: rx, tx: tx)
        }
        return NetActivity(processes: [
            NetProcess(pid: 410, name: "Screen Sharing", path: nil, system: true, rx: 91_000_000, tx: 1_420_000_000,
                       sockets: [listen(5900), link("192.0.2.44", 51022, 91_000_000, 1_420_000_000)]),
            NetProcess(pid: 388, name: "sshd", path: "/usr/sbin/sshd", system: true, rx: 220_000, tx: 610_000, sockets: [listen(22), link("192.0.2.44", 50112, 220_000, 610_000)]),
            NetProcess(pid: 402, name: "smbd", path: "/usr/sbin/smbd", system: true, rx: 3_200_000_000, tx: 48_000_000_000, sockets: [listen(445), link("192.0.2.44", 50200, 3_200_000_000, 48_000_000_000)]),
            NetProcess(pid: 925, name: "Drive Manager", path: nil, rx: 410_000, tx: 388_000, sockets: [listen(49375), link("192.0.2.44", 49380, 410_000, 388_000)]),
            NetProcess(pid: 1310, name: "Example Notes", path: nil, rx: 18_000_000, tx: 2_100_000,
                       sockets: [listen(8484, "127.0.0.1"), link("198.51.100.20", 443, 9_000_000, 1_100_000), link("198.51.100.21", 443, 9_000_000, 1_000_000)]),
            NetProcess(pid: 1311, name: "Example Notes", path: nil, rx: 4_000_000, tx: 300_000, sockets: [link("198.51.100.22", 443, 4_000_000, 300_000)]),
            NetProcess(pid: 536, name: "mDNSResponder", path: "/usr/sbin/mDNSResponder", system: true, rx: 5_500_000, tx: 4_100_000, sockets: [listen(5353, udp: true)]),
            NetProcess(pid: 2001, name: "Example Browser", path: nil, rx: 640_000_000, tx: 31_000_000,
                       sockets: (0..<6).map { link("198.51.100.\(30 + $0)", 443, 100_000_000, 5_000_000) })
        ])
    }()
}
