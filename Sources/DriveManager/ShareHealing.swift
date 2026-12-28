import Foundation
import SystemConfiguration

// A Mac's network name can change by itself: when Bonjour sees the name taken, macOS renames
// studio.local to studio-2.local, and back later. A saved share then points at a name nobody
// answers to. A paired Mac tells this one, over DriveLink's encrypted channel, which names it
// answers to now, so its shares can follow it. Only a paired Mac's own word moves a share:
// a stranger that takes the old name is never followed, and a NAS is not covered.

extension ShareHosts {
    /// This Mac's Bonjour name as it is right now, such as studio-2.local.
    static func localName() -> String? {
        (SCDynamicStoreCopyLocalHostName(nil) as String?).map { tidy($0) + ".local" }
    }

    /// A host label without the number Bonjour adds on a name clash: studio-2 is studio.
    static func base(_ label: String) -> String {
        guard let dash = label.lastIndex(of: "-"), dash != label.startIndex else { return label }
        let number = label[label.index(after: dash)...]
        return !number.isEmpty && number.allSatisfy(\.isNumber) ? String(label[..<dash]) : label
    }

    /// The share's server is named exactly as the Mac names itself.
    static func knows(_ address: String, names: [String]) -> Bool {
        guard let target = ShareTarget(address) else { return false }
        return names.map(tidy).contains(tidy(target.host))
    }

    /// Whether the share's server looks like this Mac under an older name: the same name once
    /// Bonjour's number is set aside, so studio.local, studio-2.local and studio-3.local agree.
    static func sameMac(_ address: String, names: [String]) -> Bool {
        if matches(address, names: names) { return true }
        guard let target = ShareTarget(address), target.service == nil, !isAddress(tidy(target.host)) else { return false }
        func first(_ host: String) -> String { base(host.split(separator: ".").first.map(String.init) ?? host) }
        let old = first(tidy(target.host))
        return names.map(tidy).contains { !isAddress($0) && $0.contains(".") && first($0) == old }
    }

    /// The share's address under a name the Mac answers to now, or nil when it needs no change.
    /// Prefers a name in the same domain as the old one, then a .local name, then an address.
    static func replacement(for address: String, names: [String]) -> String? {
        guard var c = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), let host = c.host else { return nil }
        let old = tidy(host), names = names.map(tidy)
        guard !names.contains(old) else { return nil }
        let hosts = names.filter { !isAddress($0) && $0.contains(".") }.sorted()
        let domain = old.split(separator: ".").dropFirst().joined(separator: ".")
        let v4 = names.filter { name in name.split(separator: ".").count == 4 && name.allSatisfy { $0.isNumber || $0 == "." } }.sorted()
        guard let next = hosts.first(where: { !domain.isEmpty && $0.hasSuffix("." + domain) }) ?? hosts.first(where: { $0.hasSuffix(".local") })
                ?? hosts.first ?? v4.first else { return nil }
        c.host = next
        return c.url.flatMap { NetworkShares.parse($0.absoluteString) }?.absoluteString
    }
}

extension Store {
    /// Called every 20 seconds: when this Mac's Bonjour name changed, tell the Macs watching it.
    func refreshOwnNames() {
        let local = ShareHosts.localName()
        guard local != lastLocalName else { return }
        lastLocalName = local
        Task.detached(priority: .utility) {
            let names = ShareHosts.ownNames()
            await MainActor.run {
                guard names != self.ownNames else { return }
                self.ownNames = names
                self.objectWillChange.send()   // the inventory paired Macs get carries the names
            }
        }
    }

    /// A paired Mac said which names it answers to. Its shares that point at a name it no longer
    /// has, and that this Mac found unreachable, move to a name it has now. Pass `move` only
    /// right after a check of the servers, so a share is not moved on a stale "unreachable":
    /// a Mac that just came back is connected here before its old name has been tried again.
    func learnNames(_ names: [String], of machine: String, named name: String, move: Bool) {
        guard !names.isEmpty, var list = file.shares else { return }
        var changed = false, moved = false
        for i in list.indices {
            let share = list[i], lost = shareOffline.contains(share.id) && shareMounts[share.id] == nil
            if share.machine == nil, ShareHosts.matches(share.url, names: names) || (lost && ShareHosts.sameMac(share.url, names: names)) {
                list[i].machine = machine
                changed = true
            }
            guard move, list[i].machine == machine, lost, busy["share:" + share.id] == nil, !ShareHosts.knows(share.url, names: names),
                  let next = ShareHosts.replacement(for: share.url, names: names) else { continue }
            let id = NetworkShares.key(next)
            guard !list.contains(where: { $0.id == id }) else { continue }
            forgetShareState(share.id)
            list[i].url = next
            shareStatus[id] = "\(name) changed its name. Now using \(URL(string: next)?.host ?? next)."
            changed = true; moved = true
        }
        guard changed else { return }
        file.shares = list
        saveFile()
        if moved { mountSharesIfNeeded() }
    }

    func forgetShareState(_ id: String) {
        shareStatus[id] = nil; shareRetry[id] = nil; shareMissed[id] = nil; sharesAway[id] = nil
        shareSeen.remove(id); shareOffline.remove(id); sharesHeld.remove(id)
    }

    /// Changes a saved share's address. Returns why it was refused, or nil.
    func updateShare(_ share: NetworkShare, to typed: String) -> String? {
        guard let url = NetworkShares.parse(typed) else { return "Use an address like smb://server/share, without a password." }
        guard let i = file.shares?.firstIndex(where: { $0.id == share.id }) else { return "That share is no longer in the list." }
        let id = NetworkShares.key(url.absoluteString)
        if id != share.id {
            guard !shares.contains(where: { $0.id == id }) else { return "That share is already in the list." }
            forgetShareState(share.id)
            file.shares?[i].machine = nil   // a new server: let it be recognised again
        }
        file.shares?[i].url = url.absoluteString
        saveFile()
        mountSharesIfNeeded()
        return nil
    }
}
