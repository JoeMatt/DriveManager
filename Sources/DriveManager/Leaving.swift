import AppKit
import DriveLink
import Foundation

// A Mac that is about to restart tells the paired Macs connected to it. Each unmounts the shares
// it has from that Mac and answers; the Mac goes ahead when all have answered or time is up.
// The notice travels on DriveLink's encrypted channel, so only a paired Mac can make another
// unmount anything. Servers without Drive Manager are covered by ShareWatch.swift alone.

/// Sent to every connected Mac by the one that is going away.
struct RemoteLeaving: Codable {
    var id: String
    /// Every name and address the Mac answers to, to match against share addresses.
    var names: [String]
    var seconds: Int
    var why: String   // "restart" or "shutdown"
}

/// A connected Mac's answer: the shares it still has mounted.
struct RemoteReleased: Codable {
    var id: String
    var kept: [String]
}

/// This Mac's own notice, while it waits for answers and after.
struct Leaving: Equatable {
    var id: String
    var why: String
    var ends: Date
    /// Macs that have not answered: id to name.
    var waiting: [String: String]
    /// Mac name to the shares it could not unmount.
    var kept: [String: [String]] = [:]
    var done = false
}

/// A share that stays unmounted because its Mac said it is going away.
struct ShareAway: Equatable {
    var notice: String
    var until: Date
}

enum ShareHosts {
    static func isAddress(_ s: String) -> Bool { s.contains(":") || s.allSatisfy { $0.isNumber || $0 == "." } }
    static func tidy(_ s: String) -> String {
        let t = s.lowercased()
        return t.hasSuffix(".") ? String(t.dropLast()) : t
    }

    /// Every name and address this Mac answers to. Can take a moment: call off the main thread.
    static func ownNames() -> [String] {
        let host = Host.current()
        var names = Set((host.names + host.addresses + [ProcessInfo.processInfo.hostName, host.localizedName ?? "", localName() ?? ""]).map(tidy))
        names = names.filter { !$0.isEmpty && $0 != "localhost" && !$0.hasPrefix("127.") && $0 != "::1" && !$0.hasPrefix("fe80") }
        return names.sorted()
    }

    /// Whether a share address points at the Mac with these names. Host names match on their
    /// first part too, so studio.lan and studio.local are the same Mac.
    static func matches(_ address: String, names: [String]) -> Bool {
        guard let target = ShareTarget(address) else { return false }
        let host = tidy(target.host), names = Set(names.map(tidy))
        if names.contains(host) { return true }
        guard target.service == nil, !isAddress(host) else { return false }
        let first = host.split(separator: ".").first.map(String.init)
        return names.contains { !isAddress($0) && $0.contains(".") && $0.split(separator: ".").first.map(String.init) == first }
    }
}

enum PowerOff {
    /// How long a restart from the Apple menu is held. macOS gives up on a restart when an app
    /// takes much longer to quit, and does not say how long that is, so this stays short.
    static let systemWait = 20
    static let askedWait = 60

    private static func code(_ s: String) -> OSType { s.utf8.reduce(0) { $0 << 8 | OSType($1) } }

    /// "restart" or "shutdown" when the app is being quit for one. Nil for a plain quit or a
    /// log out, which leave this Mac's shares running.
    static func reason() -> String? {
        guard let why = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: code("why?")) else { return nil }
        switch why.enumCodeValue {
        case code("rest"): return "restart"
        case code("shut"): return "shutdown"
        default: return nil
        }
    }
}

extension NetworkShares {
    /// Unmounts the way Finder does: refused while files are open. Returns nil on success.
    static func unmountPolitely(_ path: String) async -> String? {
        await withCheckedContinuation { (answer: CheckedContinuation<String?, Never>) in
            FileManager.default.unmountVolume(at: URL(fileURLWithPath: path), options: [.withoutUI]) { error in
                answer.resume(returning: error?.localizedDescription)
            }
        }
    }

    static func name(_ address: String) -> String {
        URLComponents(string: address).map { ($0.path as NSString).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 } ?? address
    }
}

extension Store {
    // MARK: The Mac that is going away

    var asksBeforePowerOff: Bool { UserDefaults.standard.object(forKey: "askBeforePowerOff") as? Bool ?? true }

    /// Tells every connected Mac that this one is going away, and returns once each has answered
    /// or left, or `seconds` have passed.
    func askClientsToLetGo(why: String, seconds: Int) async {
        let clients = remoteClients?() ?? []
        guard !clients.isEmpty, leaving == nil || leaving?.done == true else { return }
        let id = UUID().uuidString
        let ends = Date().addingTimeInterval(TimeInterval(seconds))
        leaving = Leaving(id: id, why: why, ends: ends, waiting: Dictionary(clients.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }))
        if let body = try? LinkBody.encode(RemoteLeaving(id: id, names: ownNames, seconds: seconds, why: why)) { remoteBroadcast?("leaving", body) }
        while Date() < ends, let now = leaving, now.id == id, !now.waiting.isEmpty {
            // A Mac that disconnected has nothing left to say.
            let here = Set((remoteClients?() ?? []).map(\.id))
            let still = now.waiting.filter { here.contains($0.key) }
            if still != now.waiting { leaving?.waiting = still }
            try? await Task.sleep(for: .milliseconds(250))
        }
        if leaving?.id == id { leaving?.done = true }
    }

    /// Takes the notice back: connected Macs mount this Mac's shares again.
    func tellClientsToStay() {
        guard let now = leaving else { return }
        leaving = nil
        if let body = try? LinkBody.encode(RemoteDeviceRef(id: now.id)) { remoteBroadcast?("staying", body) }
    }

    func released(_ answer: RemoteReleased, by peer: (id: String, name: String)) {
        guard leaving?.id == answer.id else { return }
        leaving?.waiting[peer.id] = nil
        leaving?.kept[peer.name] = answer.kept.isEmpty ? nil : Array(answer.kept.prefix(32))
    }

    var leavingText: String? {
        guard let now = leaving else { return nil }
        if !now.done { return "Waiting for \(now.waiting.values.sorted().joined(separator: ", "))…" }
        var parts: [String] = []
        if !now.waiting.isEmpty { parts.append("No answer from \(now.waiting.values.sorted().joined(separator: ", ")).") }
        for (mac, shares) in now.kept.sorted(by: { $0.key < $1.key }) { parts.append("\(mac) still has \(shares.joined(separator: ", ")) mounted.") }
        return parts.isEmpty ? "Every connected Mac has unmounted this Mac's shares." : parts.joined(separator: " ")
    }

    // MARK: A Mac that has its shares mounted

    /// Unmounts the shares this Mac has from the Mac that sent `notice`, trying again while files
    /// are open, until shortly before that Mac stops waiting. Returns the shares still mounted.
    func letGo(_ notice: RemoteLeaving, of machine: String) async -> [String] {
        let seconds = min(max(notice.seconds, 5), 600)
        let deadline = Date().addingTimeInterval(TimeInterval(seconds))
        // Shares from that Mac that were mounted some other way, such as in Finder, go too: they
        // stop working when it restarts. They are not on the list, so they are not mounted again.
        let listed = Set(shares.map(\.id))
        let mountedNow = await Task.detached { NetworkShares.mounted() }.value
        let others = mountedNow.keys.filter { !listed.contains($0) && ShareHosts.matches($0, names: notice.names) }.sorted()
        defer { for id in others { sharesAway[id] = nil } }
        let mine = shares.filter { ShareHosts.matches($0.url, names: notice.names) } + others.map { NetworkShare(url: $0, auto: false) }
        guard !mine.isEmpty else { return [] }
        // Held back until the other Mac is seen to go down, or for five minutes if it never does.
        for share in mine { sharesAway[share.id] = ShareAway(notice: notice.id, until: deadline.addingTimeInterval(300)) }
        let answerBy = deadline.addingTimeInterval(-min(3, Double(seconds) / 4))
        // A mount that started before the notice would finish after the answer: wait for it.
        while mine.contains(where: { busy["share:" + $0.id] != nil }), Date() < answerBy {
            try? await Task.sleep(for: .milliseconds(250))
        }
        shareMounts = await Task.detached { NetworkShares.mounted() }.value
        var left = mine.filter { shareMounts[$0.id] != nil }
        guard !left.isEmpty else { return mine.filter { busy["share:" + $0.id] != nil }.map { NetworkShares.name($0.url) } }
        let doing = notice.why == "shutdown" ? "shutting down" : "restarting"
        banner = "\(machine) is \(doing). Its shares unmount within \(seconds) seconds: save your work."
        while true {
            for share in left {
                guard let path = shareMounts[share.id], busy["share:" + share.id] == nil else { continue }
                busy["share:" + share.id] = "Unmounting"
                let problem = await NetworkShares.unmountPolitely(path)
                busy["share:" + share.id] = nil
                shareStatus[share.id] = problem.map { "\(machine) is \(doing). Still mounted: \($0)" } ?? "Unmounted while \(machine) is \(doing). Mounts when it is back."
            }
            shareMounts = await Task.detached { NetworkShares.mounted() }.value
            left = left.filter { shareMounts[$0.id] != nil }
            let wanted = mine.contains { sharesAway[$0.id]?.notice == notice.id }   // false once the Mac said it is staying
            if left.isEmpty || !wanted || Date() >= answerBy { break }
            try? await Task.sleep(for: .seconds(2))
        }
        if !left.isEmpty, forcesLostShares, mine.contains(where: { sharesAway[$0.id]?.notice == notice.id }) {
            for share in left {
                guard let path = shareMounts[share.id] else { continue }
                if await Task.detached(operation: { NetworkShares.drop(path, force: true) }).value == nil {
                    shareStatus[share.id] = "Unmounted while \(machine) is \(doing). Mounts when it is back."
                }
            }
            shareMounts = await Task.detached { NetworkShares.mounted() }.value
            left = left.filter { shareMounts[$0.id] != nil }
        }
        return left.map { NetworkShares.name($0.url) }
    }

    /// The Mac that sent a notice is staying after all: mount its shares again.
    func stay(notice id: String) {
        let back = sharesAway.filter { $0.value.notice == id }.keys
        guard !back.isEmpty else { return }
        for share in back { sharesAway[share] = nil; shareRetry[share] = nil }
        mountSharesIfNeeded()
    }
}
