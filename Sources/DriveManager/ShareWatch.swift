import Foundation
import Network

// Following the network: an automatic share is unmounted when its server stops answering, and
// mounted again when the server answers. Checked every 20 seconds and whenever the network changes.

/// Where a share's server listens.
struct ShareTarget: Hashable {
    /// A host name or address, or a Bonjour service name when `service` is set.
    var host: String
    var port: Int
    /// The Bonjour type, such as "_smb._tcp", for an address like smb://Studio._smb._tcp.local/Media.
    var service: String?

    init?(_ address: String) {
        guard let c = URLComponents(string: address), let scheme = c.scheme?.lowercased(), var host = c.host, !host.isEmpty else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        port = c.port ?? NetworkShares.defaultPort(scheme)
        if let dot = host.range(of: "._"), let end = host.range(of: "._tcp", options: .backwards), dot.lowerBound < end.lowerBound {
            self.host = String(host[..<dot.lowerBound])
            service = String(host[host.index(after: dot.lowerBound)..<end.upperBound])
        } else {
            self.host = host
        }
    }

    var endpoint: NWEndpoint? {
        if let service { return .service(name: host, type: service, domain: "local.", interface: nil) }
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return nil }
        return .hostPort(host: NWEndpoint.Host(host), port: port)
    }
}

enum ShareStep: Equatable { case nothing, mount, unmount }

enum ShareProbe {
    /// How many checks in a row must fail before a mounted share counts as lost.
    static let misses = 3

    private final class Once: @unchecked Sendable { var done = false }   // touched on one queue only

    /// True when the server accepts a connection on its file-sharing port within `timeout`.
    static func reachable(_ target: ShareTarget, timeout: TimeInterval = 3) async -> Bool {
        guard let endpoint = target.endpoint else { return false }
        let queue = DispatchQueue(label: "share-probe")
        let connection = NWConnection(to: endpoint, using: .tcp)
        let once = Once()
        return await withCheckedContinuation { (answer: CheckedContinuation<Bool, Never>) in
            let finish: @Sendable (Bool) -> Void = { up in
                guard !once.done else { return }
                once.done = true
                connection.cancel()
                answer.resume(returning: up)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                default: break   // waiting for a route is ended by the timeout
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(false) }
        }
    }

    /// What to do with one automatic share after a check.
    /// - `seen`: the server answered at least once while the share was mounted, which shows the
    ///   check works for this server. A share whose server never answers a check is left alone.
    /// - `offline`: this app found the server gone earlier, so its return is a reason to mount.
    static func step(reachable: Bool, mounted: Bool, missed: Int, seen: Bool, offline: Bool, unmountLost: Bool) -> ShareStep {
        if reachable { return !mounted && offline ? .mount : .nothing }
        return mounted && seen && unmountLost && missed >= misses ? .unmount : .nothing
    }
}

extension NetworkShares {
    /// Unmounts without asking Finder or the server, which is what works once a server is gone.
    /// Without `force` a share with files open stays mounted. Blocks. Returns nil on success.
    static func drop(_ path: String, force: Bool) -> String? {
        if Darwin.unmount(path, force ? MNT_FORCE : 0) == 0 { return nil }
        return errno == EBUSY ? "files are open" : String(cString: strerror(errno))
    }
}

extension Store {
    var unmountsLostShares: Bool { file.unmountLostShares ?? true }
    var forcesLostShares: Bool { file.forceLostShares ?? false }

    func setUnmountsLostShares(_ on: Bool) { file.unmountLostShares = on ? nil : false; saveFile() }
    func setForcesLostShares(_ on: Bool) { file.forceLostShares = on ? true : nil; saveFile() }

    func watchShares() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            // This Mac's names and addresses change with the network; a restart notice sends them.
            let names = ShareHosts.ownNames()
            Task { @MainActor in
                self?.ownNames = names
                // Joining or leaving a network: give it a moment to settle, then look.
                try? await Task.sleep(for: .seconds(2))
                self?.checkShares()
            }
        }
        monitor.start(queue: .global(qos: .utility))
        pathMonitor = monitor
        Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshOwnNames()
                self?.checkShares()
            }
        }
    }

    /// Asks each automatic share's server whether it is there, then mounts or unmounts to match.
    func checkShares() {
        guard !shareChecking else { return }
        let watched = shares.filter { $0.auto && !sharesHeld.contains($0.id) }
        guard !watched.isEmpty else { return }
        shareChecking = true
        Task {
            var answers: [ShareTarget: Bool] = [:]
            for share in watched {
                guard let target = ShareTarget(share.url), answers[target] == nil else { continue }
                answers[target] = await ShareProbe.reachable(target)
            }
            let mounts = await Task.detached { NetworkShares.mounted() }.value
            shareMounts = mounts
            shareChecking = false
            for share in watched {
                guard let target = ShareTarget(share.url), let up = answers[target] else { continue }
                checked(share, reachable: up)
            }
            // A share just found unreachable may belong to a paired Mac that changed its name.
            for group in remote { if let names = group.inventory.names { learnNames(names, of: group.id, named: group.name, move: true) } }
        }
    }

    /// The server is gone: its return, seen by a check, mounts the share. The timed retries of
    /// `mountSharesIfNeeded` stay as a fallback, but slowly, so a dead server is not tried on every scan.
    private func markOffline(_ id: String) {
        shareOffline.insert(id)
        if (shareRetry[id]?.at ?? .distantPast) < Date().addingTimeInterval(300) { shareRetry[id] = (Date().addingTimeInterval(300), 300) }
    }

    private func checked(_ share: NetworkShare, reachable: Bool) {
        let id = share.id, mounted = shareMounts[id] != nil
        guard shares.contains(where: { $0.id == id && $0.auto }), !sharesHeld.contains(id), busy["share:" + id] == nil else { return }
        if let away = sharesAway[id] {
            // Its Mac said it was going away. Once that Mac is seen gone, or never went, the
            // share goes back to following the server.
            guard !reachable || away.until < Date() else { return }
            sharesAway[id] = nil
            if !mounted { markOffline(id) }
        }
        shareMissed[id] = reachable ? nil : (shareMissed[id] ?? 0) + 1
        if reachable && mounted { shareSeen.insert(id) }
        if !mounted { shareSeen.remove(id) }
        if !reachable && !mounted && !shareOffline.contains(id) {
            markOffline(id)
            shareStatus[id] = "The server is not on the network. Mounts when it is back."
        }
        switch ShareProbe.step(reachable: reachable, mounted: mounted, missed: shareMissed[id] ?? 0, seen: shareSeen.contains(id),
                               offline: shareOffline.contains(id), unmountLost: unmountsLostShares) {
        case .nothing:
            break
        case .mount:
            shareOffline.remove(id)
            shareRetry[id] = nil
            mountShare(share, askUser: false)
        case .unmount:
            guard let path = shareMounts[id] else { return }
            let force = forcesLostShares
            busy["share:" + id] = "Unmounting"
            Task.detached(priority: .utility) {
                let problem = NetworkShares.drop(path, force: force)
                let mounts = NetworkShares.mounted()
                await MainActor.run {
                    self.busy["share:" + id] = nil
                    self.shareMounts = mounts
                    if let problem {
                        self.shareStatus[id] = "The server went away. Still mounted: \(problem)."
                    } else {
                        self.markOffline(id)
                        self.shareSeen.remove(id)
                        self.shareStatus[id] = "Unmounted when the server went away. Mounts when it is back."
                    }
                }
            }
        }
    }
}
