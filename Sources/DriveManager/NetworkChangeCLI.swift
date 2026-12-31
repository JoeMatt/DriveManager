import Foundation

// The command line's way to plan, apply, keep and undo network changes, and the rehearsal that
// CI runs. `--network-plan` only prints. `--network-apply` goes through the helper like the app.

extension NetChangeContext {
    /// What this Mac's own picture says about the moment: which services carry traffic.
    static func local(snapshot: NetworkSnapshot, settings: NetSettings, remote: Bool = false, taken: [String: String] = [:]) -> NetChangeContext {
        func service(_ i: NetInterface) -> String? { settings.service(device: i.id) }
        return NetChangeContext(remote: remote,
                                connected: snapshot.interfaces.filter { $0.order != nil && $0.connected }.compactMap(service),
                                primary: snapshot.interfaces.first { $0.primary }.flatMap(service),
                                taken: taken)
    }
}

enum NetChangeWords {
    static let usage = """
    Changes are written as words:
      on <service> | off <service>          turn a network service on or off
      first <service>                       put it first in the service order
      dhcp <service>                        address from DHCP
      manual <service> <ip> <mask> <router> a fixed address
      dns <service> <address>... | none     DNS servers (none: from the network)
      search <service> <domain>... | none   search domains
      routes <service> <destination> <mask> <gateway>... | none
      firewall on|off, stealth on|off, blockall on|off
    """

    static func parse(_ words: [String], settings: NetSettings) -> (changes: [NetChange], problem: String?) {
        guard let verb = words.first else { return ([], usage) }
        let rest = Array(words.dropFirst())
        func flag() -> Bool? { rest.count == 1 ? (rest[0] == "on" ? true : rest[0] == "off" ? false : nil) : nil }
        func values() -> [String] { rest.dropFirst() == ["none"] ? [] : Array(rest.dropFirst()) }
        switch verb {
        case "firewall": if let on = flag() { return ([.firewallOn(on)], nil) }
        case "stealth": if let on = flag() { return ([.firewallStealth(on)], nil) }
        case "blockall": if let on = flag() { return ([.firewallBlockAll(on)], nil) }
        default: break
        }
        guard let service = rest.first else { return ([], usage) }
        switch (verb, rest.count) {
        case ("on", 1): return ([.serviceEnabled(service: service, on: true)], nil)
        case ("off", 1): return ([.serviceEnabled(service: service, on: false)], nil)
        case ("first", 1): return ([.serviceOrder([service] + settings.order.filter { $0 != service })], nil)
        case ("dhcp", 1): return ([.dhcp(service: service)], nil)
        case ("manual", 4): return ([.manual(service: service, ip: rest[1], mask: rest[2], router: rest[3])], nil)
        case ("dns", 2...): return ([.dns(service: service, servers: values())], nil)
        case ("search", 2...): return ([.searchDomains(service: service, domains: values())], nil)
        case ("routes", 2...):
            let v = values()
            guard v.count % 3 == 0 else { return ([], "Each route is three words: destination, mask, gateway.") }
            return ([.routes(service: service, routes: stride(from: 0, to: v.count, by: 3).map { NetStaticRoute(destination: v[$0], mask: v[$0 + 1], gateway: v[$0 + 2]) })], nil)
        default: return ([], usage)
        }
    }
}

enum NetChangeCLI {
    /// The words after a flag, up to the next flag.
    private static func words(after flag: String) -> [String] {
        guard let i = CommandLine.arguments.firstIndex(of: flag) else { return [] }
        return Array(CommandLine.arguments[(i + 1)...].prefix { !$0.hasPrefix("--") })
    }
    private static func value(_ flag: String) -> String? { words(after: flag).first }

    /// `--rehearse <folder>` points every command at a pretend Mac kept in that folder.
    private static var rehearsal: String? { value("--rehearse") }
    private static var client: NetHelperClient { rehearsal.map { NetHelperClient(socket: $0 + "/helper.sock") } ?? NetHelperClient() }

    private static func current() -> (settings: NetSettings, context: NetChangeContext) {
        if let rehearsal {
            let settings = FileNetSettings(url: URL(fileURLWithPath: rehearsal + "/settings.json"), initial: .sample).read()
            return (settings, NetChangeContext(connected: settings.order.filter { settings.services[$0]?.enabled == true }, primary: settings.order.first))
        }
        let settings = SystemNetSettings().read()
        return (settings, .local(snapshot: NetworkScanner.scan(), settings: settings))
    }

    static func describe(_ changes: [NetChange], settings: NetSettings, context: NetChangeContext) -> (text: String, allowed: Bool) {
        let checked = NetChangeEngine.check(changes, current: settings, context: context)
        var lines: [String] = []
        var now = settings
        for change in changes {
            lines.append("Change: " + change.title)
            for warning in NetChangePlan.warnings(change, current: now, context: context) { lines.append("  ▲ " + warning) }
            for command in NetChangePlan.commands(for: change) { lines.append("  runs: " + command.text) }
            now = now.applying(change)
        }
        for problem in checked.problems { lines.append("REFUSED: " + problem) }
        for inverse in checked.inverses {
            for command in NetChangePlan.commands(for: inverse) { lines.append("  to put back: " + command.text) }
        }
        return (lines.joined(separator: "\n"), checked.problems.isEmpty)
    }

    /// DriveManager --network-plan <words>: shows what a change would run. Changes nothing.
    static func plan() -> Bool {
        let (settings, context) = current()
        let parsed = NetChangeWords.parse(words(after: "--network-plan"), settings: settings)
        if let problem = parsed.problem { print(problem); return false }
        let described = describe(parsed.changes, settings: settings, context: context)
        print(described.text)
        print(described.allowed ? "Nothing was changed. This is only the plan." : "Nothing was changed.")
        return described.allowed
    }

    private static func show(_ status: NetChangeStatus) {
        if let p = status.pending {
            print(p.failedReverts > 0 ? "Putting back failed and is being retried: \(p.title)" : "Waiting to be kept: \(p.title). Undone in \(status.remaining) s.")
        } else {
            print("No change is waiting.")
        }
        if let l = status.last { print("Last kept change: \(l.title)") }
        print("Paired Macs may ask for changes: \(status.remoteAllowed ? "yes" : "no")")
        if status.version != NetHelper.version { print("The helper is a different version (\(status.version)). Update it with: \(NetHelper.setupCommand)") }
    }

    private static func missing() -> Bool {
        print("The network helper is not installed or not answering. Install it with: \(NetHelper.setupCommand)")
        return false
    }

    /// DriveManager --network-status
    static func status() -> Bool {
        guard let status = client.status else { return missing() }
        show(status)
        return true
    }

    /// DriveManager --network-apply <words> [--seconds n]: applies through the helper, then waits
    /// for "keep" to be typed. Anything else, or silence, and the helper puts the old settings back.
    static func apply() -> Bool {
        let (settings, context) = current()
        let parsed = NetChangeWords.parse(words(after: "--network-apply"), settings: settings)
        if let problem = parsed.problem { print(problem); return false }
        let described = describe(parsed.changes, settings: settings, context: context)
        print(described.text)
        guard described.allowed else { print("Nothing was changed."); return false }
        guard client.status != nil else { return missing() }
        var request = NetHelperRequest(op: "apply", changes: parsed.changes, context: context, seconds: value("--seconds").flatMap { Int($0) })
        var token: NetAuthorization.Token?
        if rehearsal == nil, geteuid() != 0 {
            token = NetAuthorization.ask()
            guard token != nil else { print("An administrator did not approve. Nothing was changed."); return false }
            request.auth = token?.form
        }
        guard let reply = client.send(request) else { return missing() }
        token = nil
        guard reply.ok, let pending = reply.status.pending else {
            reply.problems.forEach { print("REFUSED: " + $0) }
            return false
        }
        print("Applied. Type keep and press Return within \(reply.status.remaining) seconds to keep it. Anything else undoes it now; silence undoes it when the time is up.")
        let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased()
        if answer == "keep" {
            guard let kept = client.send(NetHelperRequest(op: "confirm", id: pending.id)) else { return missing() }
            print(kept.ok ? "Kept." : "Too late: " + kept.problems.joined(separator: " "))
            return kept.ok
        }
        if answer != nil {
            let undone = client.send(NetHelperRequest(op: "revert"))
            print(undone?.ok == true ? "Undone. The old settings are back." : "The helper is putting the old settings back.")
        } else {
            print("No answer. The helper puts the old settings back when the time is up.")
        }
        return false
    }

    /// DriveManager --network-revert: undoes the waiting change now, or else the last kept one.
    static func revert() -> Bool {
        guard let status = client.status else { return missing() }
        if status.pending != nil {
            let reply = client.send(NetHelperRequest(op: "revert"))
            print(reply?.ok == true ? "Undone. The old settings are back." : (reply?.problems.joined(separator: " ") ?? "The helper did not answer."))
            return reply?.ok == true
        }
        guard status.last != nil else { print("There is nothing to undo."); return false }
        var request = NetHelperRequest(op: "undo", context: current().context)
        var token: NetAuthorization.Token?
        if rehearsal == nil, geteuid() != 0 {
            token = NetAuthorization.ask()
            guard token != nil else { print("An administrator did not approve. Nothing was changed."); return false }
            request.auth = token?.form
        }
        guard let reply = client.send(request) else { return missing() }
        token = nil
        reply.problems.forEach { print("REFUSED: " + $0) }
        if reply.ok, let p = reply.status.pending {
            print("The last change is undone: \(p.title). This is itself a change, so it comes back in \(reply.status.remaining) s unless kept: run --network-keep.")
        }
        return reply.ok
    }

    /// DriveManager --network-allow-paired on|off: whether paired Macs may ask for changes.
    static func allowPaired() -> Bool {
        guard let word = value("--network-allow-paired"), word == "on" || word == "off" else { print("Say on or off."); return false }
        guard client.status != nil else { return missing() }
        var request = NetHelperRequest(op: "allowRemote", allow: word == "on")
        var token: NetAuthorization.Token?
        if rehearsal == nil, geteuid() != 0 {
            token = NetAuthorization.ask()
            guard token != nil else { print("An administrator did not approve. Nothing was changed."); return false }
            request.auth = token?.form
        }
        guard let reply = client.send(request) else { return missing() }
        token = nil
        reply.problems.forEach { print($0) }
        if reply.ok { print("Paired Macs may ask for changes: \(reply.status.remoteAllowed ? "yes" : "no")") }
        return reply.ok
    }

    /// DriveManager --network-keep: keeps the waiting change.
    static func keep() -> Bool {
        guard let status = client.status else { return missing() }
        guard let p = status.pending else { print("No change is waiting."); return false }
        let reply = client.send(NetHelperRequest(op: "confirm", id: p.id))
        print(reply?.ok == true ? "Kept: \(p.title)" : (reply?.problems.joined(separator: " ") ?? "The helper did not answer."))
        return reply?.ok == true
    }

    /// DriveManager --network-change-selftest: rehearses the whole path against a pretend Mac in
    /// a temporary folder, through a real socket. Touches no real setting. For CI.
    static func selfTest() -> Bool {
        let folder = "/tmp/dmnet-\(getpid())"
        try? FileManager.default.removeItem(atPath: folder)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        guard NetHelper.start(rehearsal: folder) else { print("✗ the rehearsal helper did not start"); return false }
        let client = NetHelperClient(socket: folder + "/helper.sock")
        let file = FileNetSettings(url: URL(fileURLWithPath: folder + "/settings.json"))
        var passed = true
        func check(_ what: String, _ ok: Bool) { print((ok ? "✓ " : "✗ ") + what); if !ok { passed = false } }
        func send(_ request: NetHelperRequest) -> NetHelperReply { client.send(request) ?? NetHelperReply(ok: false, problems: ["no answer"]) }
        let dns = NetChange.dns(service: "Ethernet", servers: ["192.0.2.53"])

        // 1. Applied and not kept: the old setting comes back on its own.
        var reply = send(NetHelperRequest(op: "apply", changes: [dns], seconds: 2))
        check("a change is applied", reply.ok && file.read().services["Ethernet"]?.dns == ["192.0.2.53"])
        check("a second change is refused while one waits", !send(NetHelperRequest(op: "apply", changes: [.firewallOn(false)], seconds: 2)).ok)
        Thread.sleep(forTimeInterval: 4)
        check("nobody kept it, so it was undone", file.read() == .sample && send(NetHelperRequest(op: "status")).status.pending == nil)

        // 2. Applied and kept.
        reply = send(NetHelperRequest(op: "apply", changes: [dns, .serviceOrder(["Wi-Fi", "Ethernet"])], seconds: 3))
        check("two changes are applied together", reply.ok && file.read().order == ["Wi-Fi", "Ethernet"])
        check("keeping it works", send(NetHelperRequest(op: "confirm", id: reply.status.pending?.id)).ok)
        Thread.sleep(forTimeInterval: 4)
        check("a kept change stays", file.read().services["Ethernet"]?.dns == ["192.0.2.53"] && file.read().order == ["Wi-Fi", "Ethernet"])

        // 3. The kept change is undone by hand, and that is kept too.
        reply = send(NetHelperRequest(op: "undo", seconds: 3))
        check("the last kept change can be undone", reply.ok && file.read() == .sample)
        check("and the undo kept", send(NetHelperRequest(op: "confirm", id: reply.status.pending?.id)).ok)

        // 4. Undo now.
        reply = send(NetHelperRequest(op: "apply", changes: [.firewallStealth(true)], seconds: 30))
        check("undo now puts it back at once", reply.ok && send(NetHelperRequest(op: "revert")).ok && file.read() == .sample)

        // 5. Refusals.
        check("a wrong address is refused", !send(NetHelperRequest(op: "apply", changes: [.manual(service: "Ethernet", ip: "192.0.2.300", mask: "255.255.255.0", router: "192.0.2.1")])).ok)
        check("an unknown service is refused", !send(NetHelperRequest(op: "apply", changes: [.dhcp(service: "Nope")])).ok)
        let alone = NetChangeContext(remote: true, connected: ["Ethernet"], primary: "Ethernet")
        check("a paired Mac is refused while that is switched off", !send(NetHelperRequest(op: "apply", changes: [dns], context: alone)).ok)
        check("switching it on works", send(NetHelperRequest(op: "allowRemote", allow: true)).status.remoteAllowed)
        check("a paired Mac may not turn off the only connected interface",
              !send(NetHelperRequest(op: "apply", changes: [.serviceEnabled(service: "Ethernet", on: false)], context: alone)).ok)
        check("nothing was left changed", file.read() == .sample)
        print(passed ? "The rehearsal passed. No real setting was read or changed." : "The rehearsal FAILED.")
        return passed
    }
}
