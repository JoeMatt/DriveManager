import DiskArbitration
import Foundation
import NetFS
import ServiceManagement
import SwiftUI

// MARK: Volumes that should not mount by themselves

/// Asked by macOS before it mounts any volume. Runs on the main queue (see `Store.watch`).
/// Returns a dissenter, which stops the mount, for a volume whose automatic mounting is off.
let mountApprovalCallback: DADiskMountApprovalCallback = { disk, context in
    guard let context else { return nil }
    let about = DADiskCopyDescription(disk) as? [String: Any] ?? [:]
    var uuid: String?
    if let raw = about[kDADiskDescriptionVolumeUUIDKey as String] {
        let value = raw as CFTypeRef
        if CFGetTypeID(value) == CFUUIDGetTypeID() { uuid = CFUUIDCreateString(kCFAllocatorDefault, (value as! CFUUID)) as String? }
    }
    let name = about[kDADiskDescriptionVolumeNameKey as String] as? String
    let bsd = DADiskGetBSDName(disk).map { String(cString: $0) } ?? ""
    let store = Unmanaged<Store>.fromOpaque(context).takeUnretainedValue()
    let refuse = MainActor.assumeIsolated { store.refusesMount(key: uuid ?? name, bsd: bsd) }
    guard refuse else { return nil }
    return Unmanaged.passRetained(DADissenterCreate(kCFAllocatorDefault, DAReturn(truncatingIfNeeded: kDAReturnNotPermitted),
                                                    "Automatic mounting is turned off for this volume in Drive Manager." as CFString))
}

extension Store {
    func autoMounts(_ v: Volume) -> Bool { !(file.noAutoMount ?? []).contains(v.key) }

    func setAutoMount(_ v: Volume, _ on: Bool) {
        var off = Set(file.noAutoMount ?? [])
        if on { off.remove(v.key) } else { off.insert(v.key) }
        file.noAutoMount = off.isEmpty ? nil : off.sorted()
        saveFile()
    }

    /// True for a volume the user said not to mount automatically, unless the mount was asked for
    /// with this app's own Mount button.
    func refusesMount(key: String?, bsd: String) -> Bool {
        guard let key, !mountsAllowed.contains(bsd) else { return false }
        return (file.noAutoMount ?? []).contains(key)
    }

    /// macOS mounts everything while it starts, before this app is running to say no. Shortly
    /// after a start-up, unmount the volumes that should have stayed unmounted.
    func unmountAtStartUp(_ live: [Device]) {
        guard ProcessInfo.processInfo.systemUptime < 600, let off = file.noAutoMount, !off.isEmpty else { return }
        for v in live.flatMap(\.volumes) where v.mount != nil && v.mount != "/" && v.mount != "/System/Volumes/Data" && off.contains(v.key) {
            mount(v, false)
        }
    }
}

// MARK: Network shares

/// A share on another computer that this Mac should keep mounted.
struct NetworkShare: Codable, Hashable, Identifiable {
    var url: String           // smb://server/share, afp://server/share or nfs://server/path
    var auto: Bool = true     // mount when the app starts and whenever the share is found unmounted
    var machine: String?      // the paired Mac it is on, once known (ShareHealing.swift)
    var id: String { NetworkShares.key(url) }
}

enum NetworkShares {
    static let schemes = ["smb", "afp", "nfs", "cifs"]

    /// The address as typed, tidied into a URL, or nil when it is not a share address.
    static func parse(_ typed: String) -> URL? {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = URLComponents(string: t), let scheme = c.scheme?.lowercased(), schemes.contains(scheme),
              let host = c.host, !host.isEmpty, c.path.count > 1, c.password == nil else { return nil }
        return c.url
    }

    /// A server's address with no share, such as smb://studio.local, or nil.
    static func parseServer(_ typed: String) -> URL? {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = URLComponents(string: t), let scheme = c.scheme?.lowercased(), schemes.contains(scheme),
              let host = c.host, !host.isEmpty, c.path.isEmpty || c.path == "/", c.password == nil else { return nil }
        return c.url
    }

    static func defaultPort(_ scheme: String) -> Int {
        switch scheme.lowercased() {
        case "afp": 548
        case "nfs": 2049
        default: 445
        }
    }

    /// One spelling per share: lowercase scheme and server, no user name, no trailing slash. The
    /// path keeps its case (NFS exports differ by it) and a port that was typed is kept.
    static func key(_ address: String) -> String {
        guard let c = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), let host = c.host else { return address.lowercased() }
        var path = c.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return "\((c.scheme ?? "").lowercased())://\(host.lowercased())\(c.port.map { ":\($0)" } ?? "")\(path)"
    }

    /// Mounted network volumes: share key to where it is mounted.
    static func mounted() -> [String: String] {
        var out: [String: String] = [:]
        for url in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeURLForRemountingKey, .volumeIsLocalKey], options: []) ?? [] {
            guard let v = try? url.resourceValues(forKeys: [.volumeURLForRemountingKey, .volumeIsLocalKey]), v.volumeIsLocal == false,
                  let remount = v.volumeURLForRemounting else { continue }
            out[key(remount.absoluteString)] = url.path
        }
        return out
    }

    /// Mounts a share, using a password saved in the keychain. With `askUser` macOS may show its
    /// own sign-in window. Blocks until done. Returns nil on success, or why it failed.
    static func mount(_ url: URL, askUser: Bool) -> String? {
        problem(run(url, askUser: askUser).code, askUser: askUser)
    }

    /// Opens a server with no share named. macOS shows its sign-in window, then its own list of
    /// the server's shares to pick from, and mounts the ones picked. Blocks until done. Returns
    /// the address of each share it mounted, and why it failed when it did.
    static func choose(on server: URL) -> (added: [String], problem: String?) {
        let (code, paths) = run(server, askUser: true)
        return (paths.compactMap(address(ofVolumeAt:)), problem(code, askUser: true))
    }

    /// The address that mounts the network volume at `path` again, without a password.
    static func address(ofVolumeAt path: String) -> String? {
        guard let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeURLForRemountingKey, .volumeIsLocalKey]),
              v.volumeIsLocal == false, let remount = v.volumeURLForRemounting,
              var c = URLComponents(url: remount, resolvingAgainstBaseURL: false) else { return nil }
        c.password = nil
        return c.url.flatMap { parse($0.absoluteString) }?.absoluteString
    }

    private static func run(_ url: URL, askUser: Bool) -> (code: Int32, paths: [String]) {
        let open = NSMutableDictionary(), options = NSMutableDictionary()
        open["UIOption"] = askUser ? "AllowUI" : "NoUI"       // kNAUIOptionKey
        options["SoftMount"] = true                            // kNetFSSoftMountKey: a dead server gives errors, not hangs
        var points: Unmanaged<CFArray>?
        let rc = NetFSMountURLSync(url as CFURL, nil, nil, nil, open as CFMutableDictionary, options as CFMutableDictionary, &points)
        return (rc, (points?.takeRetainedValue() as? [String]) ?? [])
    }

    private static func problem(_ rc: Int32, askUser: Bool) -> String? {
        switch rc {
        case 0, EEXIST: return nil
        case EAUTH, EACCES, EPERM: return askUser ? "The server refused the sign-in." : "Needs a sign-in. Press Mount once and save the password in your keychain."
        case ENOENT: return "The server has no share with that name."
        case -128: return "Cancelled."
        default: return rc > 0 ? String(cString: strerror(rc)) : "The server could not be reached (error \(rc))."
        }
    }
}

extension Store {
    var shares: [NetworkShare] { file.shares ?? [] }

    /// Returns why the address was not added, or nil.
    func addShare(_ typed: String) -> String? {
        guard let url = NetworkShares.parse(typed) else { return "Use an address like smb://server/share, afp://server/share or nfs://server/path, without a password. Use smb://server alone to pick from its shares." }
        let share = NetworkShare(url: url.absoluteString)
        guard !shares.contains(where: { $0.id == share.id }) else { return "That share is already in the list." }
        file.shares = shares + [share]
        saveFile()
        mountShare(share, askUser: true)
        return nil
    }

    /// Lets the user pick shares on a server in macOS's own window, and keeps the ones picked.
    func chooseShares(on server: URL, named name: String) {
        let key = "server:" + NetworkShares.key(server.absoluteString)
        guard busy[key] == nil else { return }
        busy[key] = "Waiting for you to pick shares"
        Task.detached(priority: .userInitiated) {
            let (added, problem) = NetworkShares.choose(on: server)
            let mounts = NetworkShares.mounted()
            await MainActor.run {
                self.busy[key] = nil
                self.shareMounts = mounts
                var fresh = 0
                for address in added {
                    let share = NetworkShare(url: address)
                    guard !self.shares.contains(where: { $0.id == share.id }) else { continue }
                    self.file.shares = self.shares + [share]
                    fresh += 1
                }
                if fresh > 0 { self.saveFile() }
                if let problem, problem != "Cancelled." { self.message = "\(name): \(problem)" }
                else if fresh == 0 && !added.isEmpty { self.message = "Those shares on \(name) are already in the list." }
            }
        }
    }

    func removeShare(_ share: NetworkShare) {
        file.shares = shares.filter { $0.id != share.id }
        if file.shares?.isEmpty == true { file.shares = nil }
        forgetShareState(share.id)
        saveFile()
    }

    func setShareAuto(_ share: NetworkShare, _ on: Bool) {
        guard let i = file.shares?.firstIndex(where: { $0.id == share.id }) else { return }
        file.shares?[i].auto = on
        sharesHeld.remove(share.id)
        saveFile()
        if on { mountSharesIfNeeded() } else { shareOffline.remove(share.id); shareSeen.remove(share.id); shareMissed[share.id] = nil }
    }

    func mountShare(_ share: NetworkShare, askUser: Bool) {
        guard let url = URL(string: share.url), busy["share:" + share.id] == nil else { return }
        let id = share.id
        busy["share:" + id] = "Mounting"
        sharesHeld.remove(id)
        sharesAway[id] = nil
        Task.detached(priority: .utility) {
            let error = NetworkShares.mount(url, askUser: askUser)
            let mounts = NetworkShares.mounted()
            await MainActor.run {
                self.busy["share:" + id] = nil
                self.shareMounts = mounts
                guard self.shares.contains(where: { $0.id == id }) else { return }   // removed or renamed meanwhile
                self.shareStatus[id] = error
                if error == nil { self.shareRetry[id] = nil; self.shareOffline.remove(id) } else {
                    // Try again later, waiting twice as long each time, up to 15 minutes.
                    let wait = min(900, max(60, (self.shareRetry[id]?.wait ?? 30) * 2))
                    self.shareRetry[id] = (Date().addingTimeInterval(wait), wait)
                }
            }
        }
    }

    func unmountShare(_ share: NetworkShare) {
        guard let path = shareMounts[share.id], busy["share:" + share.id] == nil else { return }
        let id = share.id
        busy["share:" + id] = "Unmounting"
        sharesHeld.insert(id)   // stays unmounted until Mount is pressed or the app is reopened
        FileManager.default.unmountVolume(at: URL(fileURLWithPath: path), options: []) { error in
            let mounts = NetworkShares.mounted()
            Task { @MainActor in
                self.busy["share:" + id] = nil
                self.shareMounts = mounts
                self.shareStatus[id] = error?.localizedDescription
            }
        }
    }

    /// Called after every scan: mounts each automatic share that is not mounted and is due a try.
    func mountSharesIfNeeded() {
        for share in shares where share.auto && shareMounts[share.id] == nil && !sharesHeld.contains(share.id) && sharesAway[share.id] == nil {
            if let retry = shareRetry[share.id], retry.at > Date() { continue }
            mountShare(share, askUser: false)
        }
    }
}

// MARK: Settings

struct MountSettingsView: View {
    @EnvironmentObject var store: Store
    @State private var address = ""
    @State private var problem: String?
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @StateObject private var browser = ShareBrowser()
    @State private var editing: String?
    @State private var draft = ""
    @AppStorage("askBeforePowerOff") private var askBeforePowerOff = true

    var body: some View {
        Form {
            Section {
                Toggle("Open Drive Manager when you log in", isOn: Binding(get: { openAtLogin }, set: { on in
                    do {
                        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        problem = nil
                    } catch { problem = "Could not change the login item: \(error.localizedDescription)" }
                    openAtLogin = SMAppService.mainApp.status == .enabled
                }))
                Text("Drive Manager has to be running to mount network shares and to hold back volumes whose automatic mounting is off. Choose that per volume in a drive's side panel.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Network shares") {
                ForEach(store.shares) { share in
                    let working = store.busy["share:" + share.id] != nil
                    if editing == share.id {
                        HStack {
                            TextField("smb://server/share", text: $draft).onSubmit { save(share) }
                            Button("Save") { save(share) }
                            Button("Cancel") { editing = nil }
                        }
                    } else {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(share.url).lineLimit(1).truncationMode(.middle)
                            Text(store.busy["share:" + share.id] ?? store.shareMounts[share.id].map { "Mounted at \($0)" } ?? store.shareStatus[share.id] ?? "Not mounted")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("Automatic", isOn: Binding(get: { share.auto }, set: { store.setShareAuto(share, $0) }))
                            .toggleStyle(.checkbox).help("Mount when Drive Manager starts and whenever the share is found unmounted, and follow the server as it comes and goes")
                        if store.shareMounts[share.id] == nil {
                            Button("Mount") { store.mountShare(share, askUser: true) }.disabled(working)
                        } else {
                            Button("Unmount") { store.unmountShare(share) }.disabled(working)
                        }
                        // Edit and remove stay available while a mount is being tried: a server
                        // that never answers keeps that going for minutes at a time.
                        Button { draft = share.url; editing = share.id; problem = nil } label: { Image(systemName: "pencil") }
                            .help("Change this share's address")
                        Button(role: .destructive) { store.removeShare(share) } label: { Image(systemName: "trash") }
                            .help("Take this share off the list. It stays mounted if it is mounted now.")
                    }
                    }
                }
                HStack {
                    TextField("smb://server/share", text: $address).onSubmit(add)
                    Button("Add", action: add).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text("SMB, AFP and NFS addresses. A server with no share, like smb://server, lets you pick from its shares. Passwords are never stored here: macOS asks once and keeps them in your keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("When a server goes away") {
                Toggle("Unmount its automatic shares", isOn: Binding(get: { store.unmountsLostShares }, set: { store.setUnmountsLostShares($0) }))
                Toggle("Even when files on them are open", isOn: Binding(get: { store.forcesLostShares }, set: { store.setForcesLostShares($0) }))
                    .disabled(!store.unmountsLostShares)
                Text("A server counts as gone after it has not answered for about a minute, for example when this Mac leaves the network or the server shuts down. Its shares mount again when it answers. Unsaved changes in files open on a lost share cannot be saved either way.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Before this Mac restarts or shuts down") {
                Toggle("Ask paired Macs to unmount this Mac's shares first", isOn: $askBeforePowerOff)
                HStack {
                    Button("Ask Now") { Task { await store.askClientsToLetGo(why: "restart", seconds: PowerOff.askedWait) } }
                        .disabled((store.remoteClients?().isEmpty ?? true) || store.leaving?.done == false)
                        .help("Do this before a restart that Drive Manager cannot hold, such as one started in Terminal")
                    if store.leaving?.done == true {
                        Button("Tell Them to Stay") { store.tellClientsToStay() }
                    }
                    Spacer()
                }
                if let text = store.leavingText { Text(text).font(.caption) }
                Text("Paired Macs that have Drive Manager open and are connected to this Mac unmount its shares, wait while files are open, and answer when done. A restart or shutdown from the Apple menu is held for up to \(PowerOff.systemWait) seconds, and only while Drive Manager's Dock icon is showing: macOS closes apps without one at once. Ask Now waits up to \(PowerOff.askedWait) seconds. Their shares mount again when this Mac is back.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Servers on this network") {
                if browser.hosts.isEmpty {
                    Text("Looking for file servers…").foregroundStyle(.secondary)
                }
                ForEach(browser.hosts) { host in
                    let key = "server:" + NetworkShares.key(host.url?.absoluteString ?? host.id)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(host.name).lineLimit(1)
                            Text(store.busy[key] ?? "\(host.scheme.uppercased()) · \(host.host)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Choose Shares…") { if let url = host.url { store.chooseShares(on: url, named: host.name) } }
                            .disabled(store.busy[key] != nil || host.url == nil)
                            .help("Sign in and pick which of this server's shares to keep mounted")
                    }
                }
                Text("Servers that announce themselves with Bonjour. macOS asks you to sign in and shows the server's shares; the ones you pick are mounted and added above.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
        .onAppear { browser.start() }
        .onDisappear { browser.stop() }
    }

    private func save(_ share: NetworkShare) {
        problem = store.updateShare(share, to: draft)
        if problem == nil { editing = nil }
    }

    private func add() {
        if let server = NetworkShares.parseServer(address) {
            store.chooseShares(on: server, named: server.host ?? address)
            problem = nil
        } else {
            problem = store.addShare(address)
        }
        if problem == nil { address = "" }
    }
}
