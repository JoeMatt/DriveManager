import Network
import Foundation
import DiskArbitration
import IOKit
import SwiftUI

/// First-run guesses for nicknames and roles, matched on model or volume names. Edit them in the app.
private let seeds: [(match: [String], note: Note)] = [
    (["apple ssd"], Note(nickname: "STUDIO", role: .core, readMBs: 4955, writeMBs: 8606, text: "macOS, apps, runners, models")),
    (["ssd x5"], Note(nickname: "SCRATCH", role: .keep, readMBs: 2347, writeMBs: 2374, text: "Fast scratch for builds")),
    (["sandisk", "extreme 55"], Note(nickname: "MUSIC-GO", role: .portable, readMBs: 851, writeMBs: 911, text: "Carry with the laptop")),
    (["rtl9210"], Note(nickname: "GAMES", role: .keep, readMBs: 816, writeMBs: 913, text: "Steam, ROMs, NI libraries")),
    (["timemachineblack", "b75"], Note(nickname: "SP-1TB", role: .portable, text: "Holds an old Time Machine backup that will not mount")),
    (["vli manufacture"], Note(nickname: "TEST-DOCK", role: .keep, text: "Single-bay USB-C SATA dock for checking loose drives. See the Drives tab")),
    (["drobo"], Note(nickname: "VAULT-2", role: .attention, readMBs: 58, text: "All copied. Reset pending, then second copy")),
    (["expansion"], Note(nickname: "VAULT", role: .keep, readMBs: 258, writeMBs: 218, text: "Archive: the main copy of everything")),
    (["sabrent disk"], Note(nickname: "SSD-DOCK", role: .unset, text: "Sabrent 4-bay dock with loose SATA SSDs")),
    (["transcend"], Note(nickname: "ABLETON", role: .attention, text: "Old MacBook Pro SSD in a Transcend JetDrive USB case. Music projects")),
]

struct Inventory {
    var devices: [Device] = []      // connected first, then remembered-but-unplugged
    var scannedAt = Date()
    var dongles: [Dongle] = []
}

enum Scanner {
    static func scan(forceSmart: Bool = false) -> [Device] {
        var devs = HardwareScanner.devices(includeImages: UserDefaults.standard.bool(forKey: "showDiskImages"))
        let vols = VolumeScanner.volumesByDisk()
        for i in devs.indices {
            devs[i].volumes = devs[i].disks.flatMap { vols[$0] ?? [] }
            if devs[i].id.lowercased().contains("drobo") || devs[i].model.lowercased().contains("drobo") { Drobo.apply(to: &devs[i]) }
        }
        let diskOwners = Dictionary(uniqueKeysWithValues: devs.flatMap { device in
            device.disks.map { ($0, device.id) }
        })
        let smart = Smart.read(diskOwners: diskOwners, force: forceSmart)
        for i in devs.indices {
            let mine = smart.filter { devs[i].disks.contains($0.disk) }
            if !mine.isEmpty { devs[i].smart = mine }
        }
        return devs
    }
}

@MainActor
final class Store: ObservableObject {
    @Published var inventory = Inventory()
    @Published var file = NotesFile()
    /// The drive shown in the side panel. Setting it alone selects just that drive.
    @Published var selection: String? {
        didSet {
            if let selection { if !picked.contains(selection) { picked = [selection] } } else if !picked.isEmpty { picked = [] }
        }
    }
    /// Every selected drive (Command-click and Shift-click add to it). Always holds `selection`.
    @Published var picked: Set<String> = []
    /// Network shares (Automount.swift): where each is mounted, the last error, and when to retry.
    @Published var shareMounts: [String: String] = [:]
    @Published var shareStatus: [String: String] = [:]
    var shareRetry: [String: (at: Date, wait: TimeInterval)] = [:]
    var sharesHeld: Set<String> = []
    /// Following the network (ShareWatch.swift): failed checks in a row, shares whose server
    /// answered while mounted, and shares whose server this app found gone.
    var shareMissed: [String: Int] = [:]
    var shareSeen: Set<String> = []
    var shareOffline: Set<String> = []
    var shareChecking = false
    var pathMonitor: NWPathMonitor?
    /// Coordinated restarts (Leaving.swift): this Mac's own notice, shares held back because their
    /// Mac said it is going away, and the names this Mac answers to.
    @Published var leaving: Leaving?
    var sharesAway: [String: ShareAway] = [:]
    var ownNames: [String] = []
    var lastLocalName: String?
    /// The paired Macs connected to this one, and sending all of them an event. Set by RemoteCoordinator.
    var remoteClients: (() -> [(id: String, name: String)])?
    var remoteBroadcast: ((_ event: String, _ body: Data) -> Void)?
    /// BSD names being mounted with the Mount button, which a "no automatic mount" must not stop.
    var mountsAllowed: Set<String> = []
    @Published var showIgnored = UserDefaults.standard.bool(forKey: "showIgnored") {
        didSet { UserDefaults.standard.set(showIgnored, forKey: "showIgnored") }
    }
    @Published var banner: String?
    @Published var loading = true
    @Published var search = ""
    @Published var jobs: [CopyJob] = []
    @Published var busy: [String: String] = [:]     // device or volume id -> what is running on it
    @Published var message: String?                 // result of the last action, shown as an alert
    /// Drives on paired Macs (Remote.swift), and which Macs to show: "all", "local" or a Mac's id.
    @Published var remote: [RemoteGroup] = []
    @Published var machineFilter = "all"
    /// Sends a request to a paired Mac. Set by RemoteCoordinator.
    var remoteRequest: ((_ machine: String, _ method: String, _ body: Data) async throws -> Data)?
    var remoteRefresh: (() -> Void)?
    /// Live Finder icons (FinderIcons.swift): what was written to each volume, what is being
    /// written now, when to try again after a failure, and the last failure to show.
    var iconRecords = FinderIconFiles.load()
    var iconWriting: Set<String> = []
    var iconRetry: [String: Date] = [:]
    var iconsPending: Task<Void, Never>?
    @Published var iconStatus: [String: String] = [:]

    /// Devices matching the search box (name, model, tag, volume name).
    var visible: [Device] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let all = machineFilter == "local" ? inventory.devices : machineFilter == "all" ? allDevices : (remote.first { $0.id == machineFilter }?.devices ?? [])
        let pool = showIgnored ? all : all.filter { !isIgnored($0) }
        guard !q.isEmpty else { return pool }
        return pool.filter { d in
            ([name(d), d.model, d.vendor, note(d).text] + (note(d).tags ?? []) + d.volumes.flatMap { [$0.name, $0.fs] + volumeTags($0) })
                .contains { $0.lowercased().contains(q) }
        }
    }

    func isIgnored(_ d: Device) -> Bool { note(d).ignored ?? false }
    var ignoredCount: Int { allDevices.filter(isIgnored).count }
    var pickedDevices: [Device] { allDevices.filter { picked.contains($0.id) } }

    /// A click on a drive: plain selects it alone, Command adds or removes it, Shift selects
    /// everything from the last drive clicked to this one.
    /// `order` is the drives as the active view lays them out, so a Shift-click run is the run on screen.
    func pick(_ d: Device, toggle: Bool, range: Bool, order: [String]) {
        if range, let anchor = selection, let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: d.id) {
            picked.formUnion(order[min(a, b)...max(a, b)])
        } else if toggle {
            if picked.contains(d.id) {
                picked.remove(d.id)
                if selection == d.id { selection = order.first { picked.contains($0) } ?? picked.first }
            } else {
                picked.insert(d.id)
                selection = d.id
            }
        } else {
            picked = [d.id]
            selection = d.id
        }
    }

    func setIgnored(_ devices: [Device], _ on: Bool) {
        for d in devices { setNote(d.id) { $0.ignored = on ? true : nil } }
        if on && !showIgnored { selection = nil }
    }

    /// Forgets the ones that are not plugged in; a plugged-in drive would only come straight back.
    func forget(_ devices: [Device]) {
        for d in devices where !d.connected { forget(d.id) }
    }

    func mayEject(_ d: Device) -> Bool {
        // On this Mac: never the startup disk, nor a drive with a copy or a mount in progress.
        if d.machine == nil { return remoteMayEject(d) }
        return d.connected && d.bus != "Internal" && busy[d.id] == nil && d.volumes.allSatisfy { busy[$0.busyKey] == nil }
    }

    /// Every tag in use on this Mac and the paired ones, for completing what is typed.
    var knownTags: [String] {
        var all = Set(file.notes.values.flatMap { $0.tags ?? [] }).union((file.volumeTags ?? [:]).values.joined())
        for g in remote {
            all.formUnion(g.inventory.notes.values.flatMap { $0.tags ?? [] })
            all.formUnion(g.inventory.volumeTags.values.joined())
        }
        return all.sorted()
    }

    func volumeTags(_ v: Volume) -> [String] {
        if let m = v.machine { return group(m)?.inventory.volumeTags[v.key] ?? [] }
        return file.volumeTags?[v.key] ?? []
    }
    func setVolumeTags(_ v: Volume, _ tags: [String]) {
        if v.machine != nil { remoteSetVolumeTags(v, tags); return }
        var all = file.volumeTags ?? [:]
        all[v.key] = tags.isEmpty ? nil : tags
        file.volumeTags = all
        save()
        updateFinderIconsSoon()
    }

    /// The device and volume a path lives on.
    func locate(_ path: String) -> (Device, Volume)? {
        var best: (Device, Volume)?
        for d in inventory.devices where d.connected {
            for v in d.volumes {
                guard let m = v.mount, path == m || path.hasPrefix(m == "/" ? "/" : m + "/") else { continue }
                if best == nil || m.count > (best!.1.mount ?? "").count { best = (d, v) }
            }
        }
        return best
    }

    func mount(_ v: Volume, _ on: Bool) {
        if v.machine != nil { remoteMount(v, on); return }
        busy[v.id] = on ? "Mounting" : "Unmounting"
        if on { mountsAllowed.insert(v.id) }
        Task {
            let e = await DiskOps.run(on ? .mount : .unmount, bsd: v.id)
            mountsAllowed.remove(v.id)
            busy[v.id] = nil
            if let e { message = "\(v.name): \(e)" }
            refresh()
        }
    }

    func eject(_ d: Device) {
        if d.machine != nil { remoteEject(d); return }
        busy[d.id] = "Ejecting"
        Task {
            let e = await DiskOps.eject(disks: d.disks)
            busy[d.id] = nil
            message = e.map { "\(name(d)) was not ejected: \($0)" } ?? "\(name(d)) is unmounted and safe to unplug."
            refresh()
        }
    }

    /// Why a speed test must not run on this drive, or nil.
    func speedTestBlock(_ d: Device) -> String? {
        if let m = d.machine { return remoteSpeedTestBlock(d, m) }
        if !d.connected { return "Not plugged in." }
        if !d.alerts.isEmpty || d.bays.contains(where: { !$0.ok }) || note(d).role == .retire || (d.smart ?? []).contains(where: { $0.verdict == "failed" }) { return "This drive is flagged as failing; not testing it." }
        if speedTestVolume(d) == nil && speedTestCandidates(d).isEmpty { return "No volume with 6 GB free that is mounted or can be mounted." }
        return nil
    }

    /// True when a 2 GB test file can be written in this folder with room to spare.
    private func speedTestUsable(_ dir: String) -> Bool {
        let free = (try? URL(fileURLWithPath: dir).resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity) ?? 0
        return access(dir, W_OK) == 0 && free > 6 << 30
    }

    private func speedTestVolume(_ d: Device) -> String? {
        for v in d.volumes {
            guard let m = v.mount else { continue }
            let dir = m == "/" ? NSTemporaryDirectory() : m
            if speedTestUsable(dir) { return dir }
        }
        return nil
    }

    /// Unmounted volumes worth mounting for a test: big enough, and not known to be nearly full.
    func speedTestCandidates(_ d: Device) -> [Volume] {
        d.volumes.filter { v in v.mount == nil && v.size > 8 << 30 && (v.used.map { v.size - $0 > 6 << 30 } ?? true) }
    }

    func speedTest(_ d: Device) {
        if d.machine != nil { remoteSpeedTest(d); return }
        Task { if let e = await runSpeedTest(d) { message = e } }
    }

    /// Runs one test and stores the result. Returns an error text, or nil. A drive with no
    /// mounted volume has one mounted for the test and unmounted again afterwards.
    func runSpeedTest(_ d: Device) async -> String? {
        guard speedTestBlock(d) == nil, busy[d.id] == nil else { return nil }
        let id = d.id, label = name(d)
        busy[id] = "Speed test starting"
        defer { busy[id] = nil }
        var dir = speedTestVolume(d)
        var borrowed: Volume?
        var leftMounted: [String] = []   // volumes mounted for the test that would not unmount again
        if dir == nil {
            for v in speedTestCandidates(d) {
                busy[id] = "Mounting \(v.name)"
                mountsAllowed.insert(v.id)
                let refused = await DiskOps.run(.mount, bsd: v.id)
                mountsAllowed.remove(v.id)
                guard refused == nil else { continue }
                if let m = DiskOps.mountPoint(bsd: v.id), speedTestUsable(m) { dir = m; borrowed = v; break }
                if let e = await DiskOps.run(.unmount, bsd: v.id) { leftMounted.append("\(v.name) (\(e))") }
            }
        }
        let stuck = { leftMounted.isEmpty ? "" : " Left mounted: " + leftMounted.joined(separator: ", ") }
        guard let dir else {
            if !leftMounted.isEmpty { refresh() }
            return "\(label): none of its volumes could be mounted for writing with 6 GB free." + stuck()
        }
        var failure: String?
        do {
            let r = try await Task.detached(priority: .userInitiated) {
                try Benchmark.run(directory: dir) { phase, f in
                    Task { @MainActor in if self.busy[id] != nil { self.busy[id] = "\(phase) \(Int(f * 100))%" } }
                }
            }.value
            setNote(id) { $0.readMBs = r.readMBs.rounded(); $0.writeMBs = r.writeMBs.rounded(); $0.speedTestedAt = Date() }
        } catch {
            failure = "\(label): speed test failed: \(error.localizedDescription)"
        }
        if let borrowed {
            busy[id] = "Unmounting \(borrowed.name)"
            if let e = await DiskOps.run(.unmount, bsd: borrowed.id) { leftMounted.append("\(borrowed.name) (\(e))") }
            refresh()
        }
        if !leftMounted.isEmpty { failure = (failure ?? "\(label): tested.") + stuck() }
        return failure
    }

    @Published var driveLog = DriveLog.load()
    func setDrive(_ id: String, _ change: (inout DriveRecord) -> Void) {
        guard driveOwner(id) == nil, var r = driveLog[id] else { remoteSetDrive(id, change); return }
        change(&r); driveLog[id] = r; DriveLog.save(driveLog)
    }
    func forgetDrive(_ id: String) {
        guard driveOwner(id) == nil, driveLog[id] != nil else { remoteForgetDrive(id); return }
        driveLog[id] = nil; DriveLog.save(driveLog)
    }

    /// The BSD name a logged drive has right now, when it is in a dock.
    func bsd(ofDrive id: String) -> String? {
        allDevices.filter(\.connected).flatMap { $0.smart ?? [] }.first { $0.driveId == id }?.disk
    }
    func selfTest(drive id: String, kind: String) {
        if localDisk(ofDrive: id) == nil, let machine = remoteDock(id) { remoteSelfTest(id, kind, on: machine); return }
        guard let disk = bsd(ofDrive: id) else { message = "That drive is not in a dock now."; return }
        busy[id] = "Self-test"
        Task.detached {
            let (ok, text) = Smart.selfTest(disk: disk, kind: kind)
            await MainActor.run {
                self.busy[id] = nil
                self.message = ok ? text : "Self-test not started.\n\(text)"
                self.refresh(forceSmart: true)
            }
        }
    }

    @Published var testingAll = false
    private var stopTestingAll = false

    /// Drives a "speed test all" would run on, and the ones it skips with the reason.
    var speedTestPlan: (run: [Device], skip: [(Device, String)]) {
        var run: [Device] = [], skip: [(Device, String)] = []
        for d in inventory.devices where d.connected && !isIgnored(d) {
            if let why = speedTestBlock(d) { skip.append((d, why)) }
            else if speedTestVolume(d) == nil { skip.append((d, "Not mounted. Test it on its own to mount it for the test.")) }
            else { run.append(d) }
        }
        return (run, skip)
    }

    /// One drive at a time, so drives sharing a hub or dock do not slow each other down.
    func speedTestAll() {
        guard !testingAll else { return }
        let ids = speedTestPlan.run.map(\.id)
        testingAll = true; stopTestingAll = false
        Task {
            var done = 0, errors: [String] = []
            for id in ids {
                if stopTestingAll { break }
                guard let d = inventory.devices.first(where: { $0.id == id }) else { continue }
                if let e = await runSpeedTest(d) { errors.append(e) } else { done += 1 }
            }
            testingAll = false
            message = (["Speed tested \(done) of \(ids.count) drives."] + errors).joined(separator: "\n")
        }
    }

    func cancelSpeedTestAll() { stopTestingAll = true }

    func startCopy(sources: [URL], dest: URL, options: CopyOptions) {
        jobs.insert(CopyJob(sources: sources, dest: dest, options: options), at: 0)
    }

    private var session: DASession?
    private var pending: Task<Void, Never>?
    private let url: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DriveManager")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("notes.json")
    }()

    init() {
        if let d = try? Data(contentsOf: url), var saved = try? JSONDecoder().decode(NotesFile.self, from: d) {
            saved.removeLegacyDiskImages()
            file = saved
        }
        watch()
        watchShares()
        refresh()
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in Task { @MainActor in self?.refresh() } }
    }

    func note(_ d: Device) -> Note {
        if let m = d.machine { return group(m)?.inventory.notes[d.origin ?? ""] ?? Note() }
        return file.notes[d.id] ?? Note()
    }
    func name(_ d: Device) -> String { let n = note(d).nickname; return n.isEmpty ? d.model : n }

    func setNote(_ id: String, _ change: (inout Note) -> Void) {
        if let d = remoteDevice(id) { remoteSetNote(d, change); return }
        var n = file.notes[id] ?? Note()
        change(&n)
        file.notes[id] = n
        save()
        updateFinderIconsSoon()
    }

    func forget(_ id: String) {
        if let d = remoteDevice(id) { remoteForget(d); return }
        file.lastSeen[id] = nil; file.notes[id] = nil
        inventory.devices.removeAll { $0.id == id }
        picked.remove(id)
        if selection == id { selection = nil }
        save()
    }

    func saveFile() { save() }

    private func save() {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? e.encode(file) { try? d.write(to: url, options: .atomic) }
    }

    func refreshSoon() {
        pending?.cancel()
        pending = Task { try? await Task.sleep(for: .milliseconds(1200)); if !Task.isCancelled { refresh() } }
    }

    func refresh(forceSmart: Bool = false) {
        Task.detached(priority: .userInitiated) {
            let live = Scanner.scan(forceSmart: forceSmart)
            let mounts = NetworkShares.mounted()
            await MainActor.run {
                self.shareMounts = mounts
                self.apply(live)
                self.mountSharesIfNeeded()
            }
        }
    }

    private func apply(_ live: [Device]) {
        let before = Set(inventory.devices.filter(\.connected).map(\.id))
        let now = Set(live.map(\.id))
        for d in live where d.bus != diskImageBus {   // disk images come and go; nothing is kept about them
            if file.notes[d.id] == nil, let twin = file.lastSeen.values.first(where: { $0.id != d.id && $0.model == d.model && $0.size == d.size }), let n = file.notes[twin.id] {
                file.notes[d.id] = n   // same drive seen earlier through a different bridge or driver
            }
            if file.notes[d.id] == nil {
                let hay = ([d.model, d.vendor, d.id] + d.volumes.map(\.name)).joined(separator: " ").lowercased()
                file.notes[d.id] = seeds.first { $0.match.contains { hay.contains($0) } }?.note ?? Note()
            }
            file.lastSeen[d.id] = d
        }
        // A drive can show up under a weaker key when a different driver owns it; list it once.
        func twin(_ a: Device, _ b: Device) -> Bool { a.id != b.id && a.model == b.model && a.size == b.size }
        let gone = file.lastSeen.values.filter { d in !now.contains(d.id) && !live.contains { twin($0, d) } }
        let offline = gone.filter { d in !(d.id.hasPrefix("disk:") && gone.contains { twin($0, d) && !$0.id.hasPrefix("disk:") }) }.map { d -> Device in
            var d = d; d.connected = false; return d
        }.sorted { name($0) < name($1) }
        if !loading {
            let quiet = { (id: String) in self.file.notes[id]?.ignored ?? false }
            let gone = before.subtracting(now).filter { !quiet($0) }, came = now.subtracting(before).filter { !quiet($0) }
            let label = { (ids: Set<String>) in ids.compactMap { id in (live + offline).first { $0.id == id } }.map(self.name).joined(separator: ", ") }
            if !gone.isEmpty { banner = "Unplugged: \(label(gone))" } else if !came.isEmpty { banner = "Plugged in: \(label(came))" }
        }
        let dongles = Dongle.scan()
        if !loading && UserDefaults.standard.bool(forKey: "openKeyApps") {
            // A key that was not there a moment ago: open its maker's app, once per maker.
            let had = Set(inventory.dongles.map(\.id))
            var opened = Set<String>()
            for d in dongles where !had.contains(d.id) && opened.insert(d.name).inserted { d.openApp() }
        }
        inventory = Inventory(devices: live + offline, scannedAt: Date(), dongles: dongles)
        if DriveLog.record(live, name: name, into: &driveLog) { DriveLog.save(driveLog) }
        if loading { unmountAtStartUp(live) }
        loading = false
        save()
        updateFinderIcons()
    }

    private func watch() {
        guard let s = DASessionCreate(kCFAllocatorDefault) else { return }
        session = s
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let cb: DADiskAppearedCallback = { _, ctx in
            guard let ctx else { return }
            let store = Unmanaged<Store>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in store.refreshSoon() }
        }
        DARegisterDiskAppearedCallback(s, nil, cb, ctx)
        DARegisterDiskDisappearedCallback(s, nil, cb, ctx)
        DARegisterDiskMountApprovalCallback(s, nil, mountApprovalCallback, ctx)
        DASessionSetDispatchQueue(s, .main)

        // Licence keys are not disks, so DiskArbitration says nothing when one is plugged in.
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(port, .main)
        let usb: IOServiceMatchingCallback = { ctx, found in
            while case let e = IOIteratorNext(found), e != 0 { IOObjectRelease(e) }   // emptying it arms the next notice
            guard let ctx else { return }
            let store = Unmanaged<Store>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in store.refreshSoon() }
        }
        for event in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var found: io_iterator_t = 0
            if IOServiceAddMatchingNotification(port, event, IOServiceMatching("IOUSBHostDevice"), usb, ctx, &found) == KERN_SUCCESS { usb(ctx, found) }
        }
    }
}
