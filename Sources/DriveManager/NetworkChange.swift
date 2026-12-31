import Foundation

// Changing network settings. This file is the part that decides: what a change is, whether it
// is allowed, which commands carry it out, and which change puts things back. It runs nothing.
// The root helper in NetworkHelper.swift does the running, and only from what this file builds.

/// A route macOS adds whenever the service is up (`networksetup -setadditionalroutes`).
struct NetStaticRoute: Codable, Hashable {
    var destination: String
    var mask: String
    var gateway: String
}

/// The settings of one network service (Ethernet, Wi-Fi) that Drive Manager can change.
struct NetServiceSettings: Codable, Equatable {
    var device: String? = nil
    var enabled = true
    /// "dhcp", "manual", or whatever else macOS reports, which Drive Manager leaves alone.
    var method = "dhcp"
    /// Only meaningful when `method` is "manual".
    var ip = ""
    var mask = ""
    var router = ""
    /// Empty means "use what the network hands out".
    var dns: [String] = []
    var searchDomains: [String] = []
    var routes: [NetStaticRoute] = []
}

/// Everything Drive Manager can change, as it stands now.
struct NetSettings: Codable, Equatable {
    /// Service names, first one wins.
    var order: [String] = []
    var services: [String: NetServiceSettings] = [:]
    /// The application firewall. Nil when it could not be read.
    var firewallOn: Bool? = nil
    var stealth: Bool? = nil
    var blockAll: Bool? = nil

    func service(device: String) -> String? { order.first { services[$0]?.device == device } }
}

/// One change. The list is closed on purpose: the helper accepts nothing else.
enum NetChange: Codable, Equatable {
    case serviceOrder([String])
    case serviceEnabled(service: String, on: Bool)
    case dhcp(service: String)
    case manual(service: String, ip: String, mask: String, router: String)
    case dns(service: String, servers: [String])
    case searchDomains(service: String, domains: [String])
    case routes(service: String, routes: [NetStaticRoute])
    case firewallOn(Bool)
    case firewallStealth(Bool)
    case firewallBlockAll(Bool)

    var service: String? {
        switch self {
        case .serviceEnabled(let s, _), .dhcp(let s), .manual(let s, _, _, _), .dns(let s, _), .searchDomains(let s, _), .routes(let s, _): s
        case .serviceOrder, .firewallOn, .firewallStealth, .firewallBlockAll: nil
        }
    }

    /// What the change does, in words, for the preview and the log.
    var title: String {
        func list(_ items: [String], none: String) -> String { items.isEmpty ? none : items.joined(separator: ", ") }
        switch self {
        case .serviceOrder(let order): return "Service order: " + order.joined(separator: ", ")
        case .serviceEnabled(let s, let on): return "Turn \(s) \(on ? "on" : "off")"
        case .dhcp(let s): return "\(s): address from DHCP"
        case .manual(let s, let ip, let mask, let router): return "\(s): manual address \(ip), mask \(mask), router \(router)"
        case .dns(let s, let servers): return "\(s): DNS servers " + list(servers, none: "from the network")
        case .searchDomains(let s, let domains): return "\(s): search domains " + list(domains, none: "from the network")
        case .routes(let s, let routes):
            return "\(s): extra routes " + list(routes.map { "\($0.destination) mask \($0.mask) via \($0.gateway)" }, none: "none")
        case .firewallOn(let on): return "Firewall \(on ? "on" : "off")"
        case .firewallStealth(let on): return "Firewall stealth mode \(on ? "on" : "off")"
        case .firewallBlockAll(let on): return "Firewall block all incoming \(on ? "on" : "off")"
        }
    }
}

extension NetSettings {
    /// These settings after a change. The dry run uses it as its whole "network".
    func applying(_ change: NetChange) -> NetSettings {
        var out = self
        func edit(_ service: String, _ body: (inout NetServiceSettings) -> Void) {
            guard var s = out.services[service] else { return }
            body(&s)
            out.services[service] = s
        }
        switch change {
        case .serviceOrder(let order): out.order = order
        case .serviceEnabled(let s, let on): edit(s) { $0.enabled = on }
        case .dhcp(let s): edit(s) { $0.method = "dhcp"; $0.ip = ""; $0.mask = ""; $0.router = "" }
        case .manual(let s, let ip, let mask, let router): edit(s) { $0.method = "manual"; $0.ip = ip; $0.mask = mask; $0.router = router }
        case .dns(let s, let servers): edit(s) { $0.dns = servers }
        case .searchDomains(let s, let domains): edit(s) { $0.searchDomains = domains }
        case .routes(let s, let routes): edit(s) { $0.routes = routes }
        case .firewallOn(let on): out.firewallOn = on
        case .firewallStealth(let on): out.stealth = on
        case .firewallBlockAll(let on): out.blockAll = on
        }
        return out
    }
}

/// One command the helper runs. Only these two programs, by full path, with separate arguments.
struct NetCommand: Codable, Equatable {
    enum Tool: String, Codable {
        case networksetup, firewall
        var path: String {
            switch self {
            case .networksetup: "/usr/sbin/networksetup"
            case .firewall: "/usr/libexec/ApplicationFirewall/socketfilterfw"
            }
        }
    }
    var tool: Tool
    var arguments: [String]

    /// For showing to a person. Never run through a shell.
    var text: String {
        ([tool == .networksetup ? "networksetup" : "socketfilterfw"] + arguments.map { $0.contains(" ") || $0.isEmpty ? "\"\($0)\"" : $0 }).joined(separator: " ")
    }
}

/// What the app knows about the moment a change is asked for. It only makes the checks stricter.
struct NetChangeContext: Codable, Equatable {
    /// Asked for by a paired Mac, not by someone sitting at this one.
    var remote = false
    /// Services carrying traffic now.
    var connected: [String] = []
    /// The service with the default route.
    var primary: String? = nil
    /// Addresses other paired Macs hold, with the Mac's name.
    var taken: [String: String] = [:]
}

enum NetChangePlan {
    static func isIPv4(_ text: String) -> Bool { IPv4.value(text) != nil }

    static func isAddress(_ text: String) -> Bool {
        if isIPv4(text) { return true }
        var buffer = in6_addr()
        return text.contains(":") && inet_pton(AF_INET6, text, &buffer) == 1
    }

    /// A subnet mask is ones followed by zeros, and not empty or full.
    static func isMask(_ text: String) -> Bool {
        guard let v = IPv4.value(text), v != 0, v != UInt32.max else { return false }
        let inverted = ~v
        return inverted & (inverted &+ 1) == 0
    }

    static func isDomain(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 253, !text.hasPrefix("-"), !text.hasPrefix("."), !text.hasSuffix(".") else { return false }
        return text.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == ".") } && !text.contains("..")
    }

    /// The change that undoes `change`, worked out from the settings before it. Nil when the
    /// current setting cannot be put back exactly, and then the change is refused.
    static func inverse(of change: NetChange, in current: NetSettings) -> NetChange? {
        switch change {
        case .serviceOrder: return .serviceOrder(current.order)
        case .firewallOn: return current.firewallOn.map { .firewallOn($0) }
        case .firewallStealth: return current.stealth.map { .firewallStealth($0) }
        case .firewallBlockAll: return current.blockAll.map { .firewallBlockAll($0) }
        default: break
        }
        guard let name = change.service, let s = current.services[name] else { return nil }
        switch change {
        case .serviceEnabled: return .serviceEnabled(service: name, on: s.enabled)
        case .dhcp, .manual:
            if s.method == "dhcp" { return .dhcp(service: name) }
            guard s.method == "manual", isIPv4(s.ip), isMask(s.mask), isIPv4(s.router) else { return nil }
            return .manual(service: name, ip: s.ip, mask: s.mask, router: s.router)
        case .dns: return .dns(service: name, servers: s.dns)
        case .searchDomains: return .searchDomains(service: name, domains: s.searchDomains)
        case .routes: return .routes(service: name, routes: s.routes)
        default: return nil
        }
    }

    static func commands(for change: NetChange) -> [NetCommand] {
        func setup(_ arguments: [String]) -> [NetCommand] { [NetCommand(tool: .networksetup, arguments: arguments)] }
        func firewall(_ flag: String, _ on: Bool) -> [NetCommand] { [NetCommand(tool: .firewall, arguments: [flag, on ? "on" : "off"])] }
        switch change {
        case .serviceOrder(let order): return setup(["-ordernetworkservices"] + order)
        case .serviceEnabled(let s, let on): return setup(["-setnetworkserviceenabled", s, on ? "on" : "off"])
        case .dhcp(let s): return setup(["-setdhcp", s])
        case .manual(let s, let ip, let mask, let router): return setup(["-setmanual", s, ip, mask, router])
        case .dns(let s, let servers): return setup(["-setdnsservers", s] + (servers.isEmpty ? ["empty"] : servers))
        case .searchDomains(let s, let domains): return setup(["-setsearchdomains", s] + (domains.isEmpty ? ["empty"] : domains))
        case .routes(let s, let routes): return setup(["-setadditionalroutes", s] + routes.flatMap { [$0.destination, $0.mask, $0.gateway] })
        case .firewallOn(let on): return firewall("--setglobalstate", on)
        case .firewallStealth(let on): return firewall("--setstealthmode", on)
        case .firewallBlockAll(let on): return firewall("--setblockall", on)
        }
    }

    /// Reasons this change must not be made. Empty means it may go ahead.
    static func problems(_ change: NetChange, current: NetSettings, context: NetChangeContext = NetChangeContext()) -> [String] {
        var out: [String] = []
        if let name = change.service {
            guard let s = current.services[name] else { return ["There is no network service called \(name)."] }
            switch change {
            case .serviceEnabled(_, let on):
                if !on, context.remote, context.connected.contains(name), context.connected.filter({ $0 != name }).isEmpty {
                    out.append("\(name) is the only connected interface. Turning it off from another Mac would cut that Mac off.")
                }
            case .dhcp, .manual:
                if s.method != "dhcp" && s.method != "manual" {
                    out.append("\(name) is set up as \"\(s.method)\", which Drive Manager does not change.")
                }
                if case .manual(_, let ip, let mask, let router) = change {
                    out += addressProblems(ip: ip, mask: mask, router: router)
                    if let holder = context.taken[ip] { out.append("\(ip) is already used by \(holder).") }
                }
            case .dns(_, let servers):
                if servers.count > 8 { out.append("At most 8 DNS servers.") }
                out += servers.filter { !isAddress($0) }.map { "\($0) is not an IP address." }
            case .searchDomains(_, let domains):
                if domains.count > 8 { out.append("At most 8 search domains.") }
                out += domains.filter { !isDomain($0) }.map { "\($0) is not a domain name." }
            case .routes(_, let routes):
                if routes.count > 32 { out.append("At most 32 extra routes.") }
                for r in routes { out += routeProblems(r) }
            default: break
            }
        } else if case .serviceOrder(let order) = change {
            if order.sorted() != current.order.sorted() || Set(order).count != order.count {
                out.append("The new order must list every network service exactly once.")
            }
        }
        if out.isEmpty {
            if inverse(of: change, in: current) == nil {
                out.append("The current setting could not be read exactly, so it could not be put back. Nothing was changed.")
            } else if current.applying(change) == current {
                out.append("Nothing would change: this is already the setting.")
            }
        }
        return out
    }

    static func addressProblems(ip: String, mask: String, router: String) -> [String] {
        guard let address = IPv4.value(ip) else { return ["\(ip) is not an IPv4 address."] }
        guard isMask(mask), let m = IPv4.value(mask) else { return ["\(mask) is not a subnet mask."] }
        guard let gateway = IPv4.value(router) else { return ["\(router) is not an IPv4 address. Drive Manager only sets a manual address together with a router."] }
        var out: [String] = []
        if address & ~m == 0 || address & ~m == ~m { out.append("\(ip) is the network's own or broadcast address.") }
        if address & m != gateway & m { out.append("The router \(router) is not on the same network as \(ip).") }
        if address == gateway { out.append("The address and the router are the same.") }
        return out
    }

    static func routeProblems(_ r: NetStaticRoute) -> [String] {
        guard let d = IPv4.value(r.destination) else { return ["\(r.destination) is not an IPv4 address."] }
        guard let m = IPv4.value(r.mask), m == UInt32.max || isMask(r.mask) else { return ["\(r.mask) is not a subnet mask."] }
        guard isIPv4(r.gateway) else { return ["\(r.gateway) is not an IPv4 address."] }
        return d & ~m == 0 ? [] : ["\(r.destination) has bits outside the mask \(r.mask)."]
    }

    /// Things the person should know before going ahead. They do not stop the change.
    static func warnings(_ change: NetChange, current: NetSettings, context: NetChangeContext = NetChangeContext()) -> [String] {
        var out: [String] = []
        let lifeline = "If the connection drops, the old setting comes back when the countdown ends."
        switch change {
        case .serviceEnabled(let s, false):
            if context.connected == [s] { out.append("\(s) is the only connected interface. " + lifeline) }
            else if context.primary == s { out.append("\(s) carries most traffic now. " + lifeline) }
        case .dhcp(let s), .manual(let s, _, _, _), .routes(let s, _):
            if context.primary == s || context.connected == [s] { out.append("\(s) carries most traffic now. " + lifeline) }
        case .serviceOrder(let order):
            if let first = order.first, first != current.order.first { out.append("\(first) becomes the first choice for traffic. " + lifeline) }
        case .firewallOn(false):
            out.append("With the firewall off, other computers can reach every program that listens.")
        case .firewallBlockAll(true):
            out.append("Blocking all incoming connections also stops paired Macs from reaching this one. " + lifeline)
        default: break
        }
        return out
    }
}

/// Reads `networksetup`'s answers to the questions the helper asks before and after a change.
enum NetSettingsParse {
    /// `networksetup -getinfo <service>`.
    static func info(_ output: String) -> (method: String, ip: String, mask: String, router: String) {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        func value(_ key: String) -> String {
            guard let line = lines.first(where: { $0.hasPrefix(key + ":") }) else { return "" }
            let v = line.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)
            return NetChangePlan.isIPv4(v) ? v : ""
        }
        let first = lines.first ?? ""
        let method = first.hasPrefix("DHCP Configuration") ? "dhcp" : first.hasPrefix("Manual Configuration") ? "manual" : first.isEmpty ? "unknown" : first
        return (method, value("IP address"), value("Subnet mask"), value("Router"))
    }

    /// `-getdnsservers` and `-getsearchdomains`: one per line, or a sentence when none are set.
    static func list(_ output: String) -> [String] {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.contains { $0.contains(" ") } ? [] : lines
    }

    /// `-getadditionalroutes`: "destination mask gateway" per line, or a sentence when there are none.
    static func routes(_ output: String) -> [NetStaticRoute] {
        output.split(separator: "\n").compactMap { line in
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard words.count == 3, words.allSatisfy(NetChangePlan.isIPv4) else { return nil }
            return NetStaticRoute(destination: words[0], mask: words[1], gateway: words[2])
        }
    }

    /// `-getnetworkserviceenabled`.
    static func enabled(_ output: String) -> Bool { !output.lowercased().contains("disabled") }
}

/// Where settings are read from and commands are run. The real one is the Mac; the other is a
/// file, for the dry run and the tests.
protocol NetSettingsBackend {
    func read() -> NetSettings
    /// Runs one command. Returns nil when it worked, or what went wrong.
    func run(_ command: NetCommand, for change: NetChange) -> String?
}

/// The Mac's own settings. Reading needs no privileges; running does.
struct SystemNetSettings: NetSettingsBackend {
    private static func output(_ path: String, _ arguments: [String]) -> String {
        Shell.run(path, arguments).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    func read() -> NetSettings {
        var out = NetSettings()
        let setup = NetCommand.Tool.networksetup.path
        for service in NetworkParse.serviceOrder(Self.output(setup, ["-listnetworkserviceorder"])) {
            let info = NetSettingsParse.info(Self.output(setup, ["-getinfo", service.name]))
            out.order.append(service.name)
            out.services[service.name] = NetServiceSettings(
                device: service.device.isEmpty ? nil : service.device, enabled: !service.off,
                method: info.method, ip: info.method == "manual" ? info.ip : "", mask: info.method == "manual" ? info.mask : "",
                router: info.method == "manual" ? info.router : "",
                dns: NetSettingsParse.list(Self.output(setup, ["-getdnsservers", service.name])),
                searchDomains: NetSettingsParse.list(Self.output(setup, ["-getsearchdomains", service.name])),
                routes: NetSettingsParse.routes(Self.output(setup, ["-getadditionalroutes", service.name])))
        }
        let wall = NetCommand.Tool.firewall.path
        let firewall = NetworkParse.firewall(["--getglobalstate", "--getstealthmode", "--getblockall"].map { Self.output(wall, [$0]) }.joined(separator: "\n"))
        out.firewallOn = firewall.on
        out.stealth = firewall.stealth
        out.blockAll = firewall.blockAll
        return out
    }

    func run(_ command: NetCommand, for change: NetChange) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command.tool.path)
        process.arguments = command.arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return "\(command.text): \(error.localizedDescription)" }
        let said = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        process.waitUntilExit()
        // networksetup can print an error and still exit 0.
        if process.terminationStatus != 0 || said.contains("** Error") { return "\(command.text): \(said.isEmpty ? "exit \(process.terminationStatus)" : said)" }
        return nil
    }
}

/// A pretend Mac kept in one file. A command "runs" by applying its change to the file.
final class FileNetSettings: NetSettingsBackend {
    let url: URL
    /// Commands whose text contains this fail, so a failed change can be rehearsed.
    var failing: String?
    private(set) var ran: [String] = []

    init(url: URL, initial: NetSettings? = nil) {
        self.url = url
        if let initial, !FileManager.default.fileExists(atPath: url.path) { write(initial) }
    }

    func read() -> NetSettings { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(NetSettings.self, from: $0) } ?? NetSettings() }
    private func write(_ settings: NetSettings) { try? JSONEncoder().encode(settings).write(to: url, options: .atomic) }

    func run(_ command: NetCommand, for change: NetChange) -> String? {
        ran.append(command.text)
        if let failing, command.text.contains(failing) { return "\(command.text): made to fail" }
        write(read().applying(change))
        return nil
    }
}

extension NetSettings {
    /// A made-up Mac for the dry run, screenshots and tests.
    static let sample = NetSettings(
        order: ["Ethernet", "Wi-Fi"],
        services: ["Ethernet": NetServiceSettings(device: "en0"),
                   "Wi-Fi": NetServiceSettings(device: "en1", method: "manual", ip: "192.0.2.44", mask: "255.255.255.0", router: "192.0.2.1", dns: ["192.0.2.53"])],
        firewallOn: true, stealth: false, blockAll: false)
}
