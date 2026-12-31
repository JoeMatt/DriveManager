import Combine
import DriveLink
import Foundation

// Drives plugged into another Mac, and letting a paired Mac see and manage this one's.
//
// The other Mac's copy of Drive Manager does the scanning and every action; this side shows what
// it sent and asks it to act. Nicknames, roles, tags and the drive log stay in the files of the
// Mac the drives are plugged into, so both Macs show the same ones. Discovery, pairing and the
// encrypted channel are the DriveLink package. Copying between Macs is not part of this.

/// What one Mac knows about its drives, as sent to a paired Mac.
struct RemoteInventory: Codable {
    var devices: [Device] = []
    var notes: [String: Note] = [:]
    var volumeTags: [String: [String]] = [:]
    var busy: [String: String] = [:]
    /// Why a speed test would be refused, by device id. Worked out where the drive is.
    var speedBlocks: [String: String] = [:]
    var driveLog: [String: DriveRecord] = [:]
    var scannedAt = Date()
    /// Every name and address the Mac answers to now, so its shares can follow a name change.
    var names: [String]?
    /// Live Finder icons. Optional because a Mac running an older version does not send them.
    var volumeIcons: [String: VolumeIconSettings]?
    var iconBlocks: [String: String]?
    var iconStatus: [String: String]?

    /// The devices as this Mac lists them: ids that cannot collide with local ones, and a first
    /// hop naming the Mac so Rack and Wiring keep each Mac's ports apart.
    func devices(on machine: String, named name: String) -> [Device] {
        devices.prefix(512).map { original in
            var d = original
            d.origin = original.id
            d.id = original.id + "@" + machine
            d.machine = machine
            d.machineName = name
            d.volumes = d.volumes.map { var v = $0; v.machine = machine; return v }
            d.route = [Hop(id: "mac:" + machine, name: name)] + d.route.map { var h = $0; h.id += "@" + machine; return h }
            return d
        }
    }
}

/// One paired Mac in the window.
struct RemoteGroup: Identifiable {
    let id: String
    var name: String
    var inventory = RemoteInventory()
    var devices: [Device] = []
    /// Why nothing is shown, when nothing is.
    var status: String? = "Connecting…"
    /// Edits made here in the last few seconds, which an older answer must not undo.
    var edited: [String: Date] = [:]
    var busyKeys: [String] = []
}

struct RemoteNoteChange: Codable { var id: String; var note: Note }
struct RemoteTagsChange: Codable { var key: String; var tags: [String] }
struct RemoteMount: Codable { var bsd: String; var on: Bool }
struct RemoteDeviceRef: Codable { var id: String }
struct RemoteSelfTest: Codable { var drive: String; var kind: String }
struct RemoteDriveChange: Codable { var id: String; var label: String; var notes: String; var fate: Fate }
struct RemoteText: Codable { var text: String }

extension Store {
    // MARK: Showing another Mac's drives

    var allDevices: [Device] { inventory.devices + remote.flatMap(\.devices) }

    /// The local drive log plus other Macs', one record per drive: the one seen most recently,
    /// so a drive that moved to another Mac's dock shows that Mac's current reading.
    var allDriveLog: [DriveRecord] {
        var all = driveLog
        for group in remote {
            for (id, record) in group.inventory.driveLog where all[id].map({ record.lastSeen > $0.lastSeen }) ?? true { all[id] = record }
        }
        return Array(all.values)
    }

    func group(_ machine: String) -> RemoteGroup? { remote.first { $0.id == machine } }
    func remoteDevice(_ id: String) -> Device? { remote.lazy.flatMap(\.devices).first { $0.id == id } }
    /// The BSD name of a logged drive that is in a dock on this Mac now.
    func localDisk(ofDrive id: String) -> String? {
        inventory.devices.filter(\.connected).flatMap { $0.smart ?? [] }.first { $0.driveId == id }?.disk
    }
    /// The paired Mac whose dock a logged drive is in now.
    func remoteDock(_ id: String) -> String? {
        remote.first { $0.devices.contains { $0.connected && ($0.smart ?? []).contains { $0.driveId == id } } }?.id
    }
    /// The paired Mac whose record of a drive is the one shown (see `allDriveLog`), so edits go
    /// to the record on screen. Nil when this Mac's own record is.
    func driveOwner(_ id: String) -> String? {
        var newest = driveLog[id]?.lastSeen, owner: String?
        for group in remote {
            guard let seen = group.inventory.driveLog[id]?.lastSeen, newest.map({ seen > $0 }) ?? true else { continue }
            newest = seen; owner = group.id
        }
        return owner
    }

    private func change(_ machine: String, _ body: (inout RemoteGroup) -> Void) {
        guard let index = remote.firstIndex(where: { $0.id == machine }) else { return }
        body(&remote[index])
    }

    func refreshAll() {
        refresh(forceSmart: true)
        remoteRefresh?()
    }

    /// Asks the other Mac to do something. `busyKey` is cleared when it answers; `done` is shown on success.
    /// With `keepBusyOnSuccess` the key is cleared only on failure: the other Mac's own busy states take over.
    func ask(_ machine: String, _ method: String, _ value: some Encodable, busyKey: String? = nil, keepBusyOnSuccess: Bool = false, done: String? = nil) {
        guard let remoteRequest, let body = try? LinkBody.encode(value) else {
            if let busyKey { busy[busyKey] = nil }
            message = "Not connected to that Mac."
            return
        }
        Task {
            do {
                let answer = try await remoteRequest(machine, method, body)
                let text = (try? LinkBody.decode(RemoteText.self, from: answer))?.text
                if let shown = text ?? done { message = shown }
                if let busyKey, !keepBusyOnSuccess { busy[busyKey] = nil }
            } catch {
                message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                if let busyKey { busy[busyKey] = nil }
            }
        }
    }

    func show(_ theirs: RemoteInventory, from machine: String, named name: String) {
        if let names = theirs.names { learnNames(Array(names.prefix(64)), of: machine, named: name, move: false) }
        change(machine) { group in
            var next = theirs
            let now = Date()
            group.edited = group.edited.filter { now.timeIntervalSince($0.value) < 3 }
            for key in group.edited.keys {
                if key.hasPrefix("note:") {
                    let id = String(key.dropFirst(5))
                    next.notes[id] = group.inventory.notes[id]
                } else if key.hasPrefix("tags:") {
                    let id = String(key.dropFirst(5))
                    next.volumeTags[id] = group.inventory.volumeTags[id]
                } else if key.hasPrefix("icon:") {
                    let id = String(key.dropFirst(5))
                    if next.volumeIcons != nil { next.volumeIcons?[id] = group.inventory.volumeIcons?[id] }
                } else if key.hasPrefix("drive:") {
                    let id = String(key.dropFirst(6))
                    if let mine = group.inventory.driveLog[id], var record = next.driveLog[id] {
                        record.label = mine.label; record.notes = mine.notes; record.fate = mine.fate
                        next.driveLog[id] = record
                    }
                }
            }
            group.name = name
            group.inventory = next
            group.devices = next.devices(on: machine, named: name)
            group.status = nil
        }
        // Their busy states, under keys that cannot be mistaken for this Mac's.
        guard let group = group(machine) else { return }
        // Theirs from last time, and any state set here while waiting for them to answer.
        for key in group.busyKeys + busy.keys.filter({ $0.hasSuffix("@" + machine) }) { busy[key] = nil }
        var keys: [String] = []
        for (key, text) in theirs.busy.prefix(256) {
            let mine = theirs.driveLog[key] != nil && driveLog[key] == nil ? key : key + "@" + machine
            busy[mine] = text
            keys.append(mine)
        }
        change(machine) { $0.busyKeys = keys }
        if let selection, selection.hasSuffix("@" + machine), remoteDevice(selection) == nil { self.selection = nil }
    }

    func clear(_ machine: String, status: String) {
        guard let group = group(machine) else { return }
        for key in group.busyKeys { busy[key] = nil }
        change(machine) {
            $0.devices = []
            $0.inventory = RemoteInventory()
            $0.busyKeys = []
            $0.status = status
        }
        if let selection, selection.hasSuffix("@" + machine) { self.selection = nil }
    }

    // MARK: Actions on another Mac's drives (called from the matching Store methods)

    func remoteSetNote(_ d: Device, _ edit: (inout Note) -> Void) {
        guard let machine = d.machine, let origin = d.origin else { return }
        var note = group(machine)?.inventory.notes[origin] ?? Note()
        edit(&note)
        change(machine) { $0.inventory.notes[origin] = note; $0.edited["note:" + origin] = Date() }
        ask(machine, "setNote", RemoteNoteChange(id: origin, note: note))
    }

    func remoteSetVolumeTags(_ v: Volume, _ tags: [String]) {
        guard let machine = v.machine, tags != volumeTags(v) else { return }
        change(machine) { $0.inventory.volumeTags[v.key] = tags.isEmpty ? nil : tags; $0.edited["tags:" + v.key] = Date() }
        ask(machine, "setVolumeTags", RemoteTagsChange(key: v.key, tags: tags))
    }

    func remoteMount(_ v: Volume, _ on: Bool) {
        guard let machine = v.machine else { return }
        busy[v.busyKey] = on ? "Mounting" : "Unmounting"
        ask(machine, "mount", RemoteMount(bsd: v.id, on: on), busyKey: v.busyKey)
    }

    func remoteEject(_ d: Device) {
        guard let machine = d.machine, let origin = d.origin else { return }
        busy[d.id] = "Ejecting"
        ask(machine, "eject", RemoteDeviceRef(id: origin), busyKey: d.id, done: "\(name(d)) is unmounted and safe to unplug.")
    }

    func remoteSpeedTestBlock(_ d: Device, _ machine: String) -> String? {
        if !d.connected { return "Not plugged in." }
        return group(machine)?.inventory.speedBlocks[d.origin ?? ""]
    }

    func remoteSpeedTest(_ d: Device) {
        guard let machine = d.machine, let origin = d.origin, busy[d.id] == nil else { return }
        busy[d.id] = "Speed test starting"
        // The other Mac answers once the test has started; progress then comes with its busy states.
        ask(machine, "speedTest", RemoteDeviceRef(id: origin), busyKey: d.id, keepBusyOnSuccess: true)
    }

    func remoteForget(_ d: Device) {
        guard let machine = d.machine, let origin = d.origin, !d.connected else { return }
        change(machine) { $0.devices.removeAll { $0.id == d.id } }
        if selection == d.id { selection = nil }
        ask(machine, "forget", RemoteDeviceRef(id: origin))
    }

    func remoteSetDrive(_ id: String, _ edit: (inout DriveRecord) -> Void) {
        guard let machine = driveOwner(id), var record = group(machine)?.inventory.driveLog[id] else { return }
        edit(&record)
        change(machine) { $0.inventory.driveLog[id] = record; $0.edited["drive:" + id] = Date() }
        ask(machine, "setDrive", RemoteDriveChange(id: id, label: record.label, notes: record.notes, fate: record.fate))
    }

    func remoteForgetDrive(_ id: String) {
        guard let machine = driveOwner(id) else { return }
        change(machine) { $0.inventory.driveLog[id] = nil }
        ask(machine, "forgetDrive", RemoteDeviceRef(id: id))
    }

    func remoteSelfTest(_ id: String, _ kind: String, on machine: String) {
        busy[id] = "Self-test"
        ask(machine, "selfTest", RemoteSelfTest(drive: id, kind: kind), busyKey: id)
    }

    // MARK: Serving a paired Mac

    func remoteInventory() -> RemoteInventory {
        var blocks: [String: String] = [:]
        for d in inventory.devices where d.connected { blocks[d.id] = speedTestBlock(d) }
        // Busy states this Mac is only showing for another Mac are not its own.
        let theirs = Set(remote.flatMap(\.busyKeys))
        var out = RemoteInventory(devices: inventory.devices, notes: file.notes, volumeTags: file.volumeTags ?? [:],
                                  busy: busy.filter { !theirs.contains($0.key) }, speedBlocks: blocks, driveLog: driveLog,
                                  scannedAt: inventory.scannedAt)
        out.volumeIcons = file.volumeIcons ?? [:]
        out.iconBlocks = iconBlocks()
        out.iconStatus = iconStatus
        out.names = ownNames.isEmpty ? nil : ownNames
        return out
    }

    /// Whether a paired Mac may eject this device: the same rule as the menu bar's Eject.
    func remoteMayEject(_ d: Device) -> Bool {
        d.connected && !d.disks.isEmpty && d.bus != "Internal" && d.route.first?.id != "port:internal"
            && !d.volumes.contains { $0.mount == "/" || $0.mount == "/System/Volumes/Data" }
            && busy[d.id] == nil && d.volumes.allSatisfy { busy[$0.id] == nil }
            && jobs.allSatisfy { $0.run.snapshot().finished }
    }

    /// Answers one request from a paired Mac. Every action is checked here, against this Mac's
    /// own scan, exactly as its own window would check it.
    func serve(_ method: String, _ body: Data, _ connection: LinkConnection) async throws -> Data {
        func local(_ id: String) throws -> Device {
            guard let d = inventory.devices.first(where: { $0.id == id }) else { throw LinkError.remote("That drive is not known on that Mac any more.") }
            return d
        }
        let nothing = try LinkBody.encode(LinkEmpty())
        switch method {
        case "inventory":
            return try LinkBody.encode(remoteInventory())
        case "network":
            // The Network tab's LAN map (NetworkLan.swift). Read-only, and only a paired Mac gets here.
            return try LinkBody.encode(await remoteNetwork())
        // Changing this Mac's network settings from a paired Mac (NetworkRemoteChange.swift). This
        // Mac's helper refuses unless "paired Macs may ask" was switched on here, and undoes the
        // change unless the same paired Mac's "keep" arrives in time.
        case "networkSettings":
            return try LinkBody.encode(await remoteNetSettings())
        case "networkStatus":
            return try LinkBody.encode(await remoteNetStatus())
        case "networkChange":
            return try LinkBody.encode(await remoteNetApply(try LinkBody.decode(RemoteNetChange.self, from: body), from: connection.peer.name))
        case "networkKeep":
            let id = try LinkBody.decode(RemoteNetID.self, from: body).id
            return try LinkBody.encode(await remoteNetSettle("confirm", id: id.isEmpty ? nil : id, from: connection.peer.name))
        case "networkUndo":
            return try LinkBody.encode(await remoteNetSettle("revert", id: nil, from: connection.peer.name))
        case "refresh":
            refresh(forceSmart: true)
        case "setNote":
            let request = try LinkBody.decode(RemoteNoteChange.self, from: body)
            _ = try local(request.id)
            setNote(request.id) { $0 = request.note }
        case "setVolumeTags":
            let request = try LinkBody.decode(RemoteTagsChange.self, from: body)
            guard let volume = inventory.devices.flatMap(\.volumes).first(where: { $0.key == request.key }) else {
                throw LinkError.remote("That volume is not known on that Mac any more.")
            }
            setVolumeTags(volume, Array(request.tags.prefix(32)))
        case "setVolumeIcon":
            let request = try LinkBody.decode(RemoteIconChange.self, from: body)
            guard let volume = inventory.devices.flatMap(\.volumes).first(where: { $0.key == request.key }) else {
                throw LinkError.remote("That volume is not known on that Mac any more.")
            }
            setIconSettings(volume, request.settings)
        case "mount":
            let request = try LinkBody.decode(RemoteMount.self, from: body)
            guard let volume = inventory.devices.filter(\.connected).flatMap(\.volumes).first(where: { $0.id == request.bsd }) else {
                throw LinkError.remote("That volume is not there any more.")
            }
            guard volume.mount != "/", volume.mount != "/System/Volumes/Data" else { throw LinkError.remote("The startup volume stays mounted.") }
            guard busy[volume.id] == nil else { throw LinkError.remote("\(volume.name) is busy.") }
            busy[volume.id] = request.on ? "Mounting" : "Unmounting"
            if request.on { mountsAllowed.insert(volume.id) }   // asked for in the app, so "no automount" does not apply
            let failure = await DiskOps.run(request.on ? .mount : .unmount, bsd: volume.id)
            mountsAllowed.remove(volume.id)
            busy[volume.id] = nil
            refresh()
            if let failure { throw LinkError.remote("\(volume.name): \(failure)") }
        case "eject":
            let d = try local(try LinkBody.decode(RemoteDeviceRef.self, from: body).id)
            guard remoteMayEject(d) else { throw LinkError.remote("\(name(d)) cannot be ejected now: it is internal, busy or part of a running copy.") }
            busy[d.id] = "Ejecting"
            let failure = await DiskOps.eject(disks: d.disks)
            busy[d.id] = nil
            refresh()
            if let failure { throw LinkError.remote("\(name(d)) was not ejected: \(failure)") }
        case "speedTest":
            let d = try local(try LinkBody.decode(RemoteDeviceRef.self, from: body).id)
            if let block = speedTestBlock(d) { throw LinkError.remote("\(name(d)): \(block)") }
            guard busy[d.id] == nil else { throw LinkError.remote("\(name(d)) is busy.") }
            Task {
                // A failure goes to the Mac that asked, not to an alert nobody may be looking at.
                if let failure = await runSpeedTest(d) { try? await connection.emit("message", RemoteText(text: failure)) }
            }
        case "forget":
            let d = try local(try LinkBody.decode(RemoteDeviceRef.self, from: body).id)
            guard !d.connected else { throw LinkError.remote("\(name(d)) is plugged in.") }
            forget(d.id)
        case "setDrive":
            let request = try LinkBody.decode(RemoteDriveChange.self, from: body)
            guard driveLog[request.id] != nil else { throw LinkError.remote("That drive is not in that Mac's log any more.") }
            setDrive(request.id) { $0.label = request.label; $0.notes = request.notes; $0.fate = request.fate }
        case "released":
            released(try LinkBody.decode(RemoteReleased.self, from: body), by: (connection.peer.id, connection.peer.name))
        case "forgetDrive":
            let id = try LinkBody.decode(RemoteDeviceRef.self, from: body).id
            guard driveLog[id] != nil else { break }
            forgetDrive(id)
        case "selfTest":
            let request = try LinkBody.decode(RemoteSelfTest.self, from: body)
            guard ["short", "long", "abort"].contains(request.kind) else { throw LinkError.remote("Unknown self-test.") }
            guard driveLog[request.drive] != nil, let disk = localDisk(ofDrive: request.drive) else { throw LinkError.remote("That drive is not in a dock now.") }
            guard busy[request.drive] == nil else { throw LinkError.remote("A self-test request is already running.") }
            busy[request.drive] = "Self-test"
            let (ok, text) = await Task.detached { Smart.selfTest(disk: disk, kind: request.kind) }.value
            busy[request.drive] = nil
            refresh(forceSmart: true)
            guard ok else { throw LinkError.remote("Self-test not started.\n\(text)") }
            return try LinkBody.encode(RemoteText(text: text))
        default:
            throw LinkError.remote("Drive Manager on the other Mac does not know this request. Update it.")
        }
        return nothing
    }
}

@MainActor
final class RemoteCoordinator: ObservableObject {
    static let app = "drivemanager"

    let hosting: RemoteHosting
    let machines: RemoteMachines
    private let store: Store
    private var following: [String: Task<Void, Never>] = [:]
    private var links: [String: LinkConnection] = [:]
    private var watchers: Set<AnyCancellable> = []
    private var lastSent = Data()

    init(store: Store) {
        self.store = store
        machines = RemoteMachines(app: Self.app)
        hosting = RemoteHosting(app: Self.app) { [weak store] method, body, connection in
            guard let store else { throw LinkError.remote("Drive Manager is closing on that Mac.") }
            return try await store.serve(method, body, connection)
        }
        // Reading the inventory is frequent and changes nothing; everything else is logged.
        hosting.server.audited = { !["inventory", "network", "networkStatus"].contains($0) }
        store.remoteClients = { [weak self] in self?.hosting.server.connections.map { ($0.peer.id, $0.peer.name) } ?? [] }
        store.remoteBroadcast = { [weak self] event, body in self?.hosting.server.broadcast(event, body: body) }
        store.remoteRequest = { [weak self] machine, method, body in
            guard let link = self?.links[machine] else { throw LinkError.remote("Not connected to that Mac.") }
            return try await link.request(method, body: body, timeout: 120)
        }
        store.remoteRefresh = { [weak self] in
            guard let self else { return }
            for link in self.links.values { Task { _ = try? await link.request("refresh") } }
        }
        // Whatever changes here (a scan, a note, a running test) goes to the Macs that are watching.
        store.objectWillChange
            .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
            .sink { [weak self] _ in Task { @MainActor in self?.broadcast() } }
            .store(in: &watchers)
        machines.$machines
            .sink { [weak self] list in Task { @MainActor in self?.sync(list) } }
            .store(in: &watchers)
        hosting.startIfEnabled()
        machines.start()
    }

    private func broadcast() {
        guard !hosting.server.connections.isEmpty else { lastSent = Data(); return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let body = try? encoder.encode(store.remoteInventory()), body != lastSent else { return }
        lastSent = body
        hosting.server.broadcast("inventory", body: body)
    }

    /// Keeps one group per paired Mac, and a connection to each that is available.
    private func sync(_ list: [RemoteMachine]) {
        let paired = list.filter(\.paired)
        for group in store.remote where !paired.contains(where: { $0.id == group.id }) { store.clear(group.id, status: "") }
        store.remote.removeAll { group in !paired.contains { $0.id == group.id } }
        for id in following.keys where !paired.contains(where: { $0.id == id }) {
            following[id]?.cancel()
            following[id] = nil
        }
        if !["all", "local"].contains(store.machineFilter), !store.remote.contains(where: { $0.id == store.machineFilter }),
           !paired.contains(where: { $0.id == store.machineFilter }) {
            store.machineFilter = "all"
        }
        for machine in paired {
            if !store.remote.contains(where: { $0.id == machine.id }) {
                store.remote.append(RemoteGroup(id: machine.id, name: machine.name))
            }
            if machine.state == .available {
                if following[machine.id] == nil { follow(machine) }
            } else if following[machine.id] == nil {
                store.clear(machine.id, status: Self.text(machine.state))
            }
        }
        store.remote.sort { $0.name.lowercased() < $1.name.lowercased() }
    }

    private func follow(_ machine: RemoteMachine) {
        following[machine.id] = Task { [weak self] in
            guard let self else { return }
            do {
                let link = try await self.machines.connection(to: machine.id)
                self.links[machine.id] = link
                self.store.show(try await link.request("inventory", LinkEmpty(), as: RemoteInventory.self), from: machine.id, named: machine.name)
                for await event in link.events {
                    if event.name == "inventory", let inventory = try? event.decode(RemoteInventory.self) {
                        self.store.show(inventory, from: machine.id, named: machine.name)
                    } else if event.name == "message", let message = try? event.decode(RemoteText.self) {
                        self.store.message = "\(machine.name): \(message.text)"
                    } else if event.name == "leaving", let notice = try? event.decode(RemoteLeaving.self) {
                        // Unmounting can take until the other Mac's deadline; keep reading events meanwhile.
                        Task {
                            let kept = await self.store.letGo(notice, of: machine.name)
                            _ = try? await link.request("released", RemoteReleased(id: notice.id, kept: kept), as: LinkEmpty.self)
                        }
                    } else if event.name == "staying", let notice = try? event.decode(RemoteDeviceRef.self) {
                        self.store.stay(notice: notice.id)
                    }
                }
                self.store.clear(machine.id, status: "The connection closed.")
            } catch {
                self.store.clear(machine.id, status: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            self.links[machine.id] = nil
            self.following[machine.id] = nil
            // If it is still there, the next change in the list reconnects; try once now too.
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled { self.sync(self.machines.machines) }
        }
    }

    static func text(_ state: RemoteMachine.State) -> String {
        switch state {
        case .available: "Connecting…"
        case .needsPairing: "Not paired."
        case .appNotRunning: "Drive Manager is not open there, or remote management is off."
        case .offline: "Not on the network."
        case .versionMismatch: "Runs a different version. Update Drive Manager on both Macs."
        }
    }
}
