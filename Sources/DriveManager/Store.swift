import Foundation
import DiskArbitration
import SwiftUI

/// First-run guesses for nicknames and roles, matched on model or volume names. Edit them in the app.
private let seeds: [(match: [String], note: Note)] = [
    (["apple ssd"], Note(nickname: "STUDIO", role: .core, readMBs: 4955, writeMBs: 8606, text: "macOS, apps, runners, models")),
    (["ssd x5"], Note(nickname: "SCRATCH", role: .keep, readMBs: 2347, writeMBs: 2374, text: "Fast scratch for builds")),
    (["sandisk", "extreme 55"], Note(nickname: "MUSIC-GO", role: .portable, readMBs: 851, writeMBs: 911, text: "Carry with the laptop")),
    (["rtl9210"], Note(nickname: "GAMES", role: .keep, readMBs: 816, writeMBs: 913, text: "Steam, ROMs, NI libraries")),
    (["timemachineblack", "b75"], Note(nickname: "SPARE-1", role: .drawer, text: "Old Time Machine, owner unknown")),
    (["drobo"], Note(nickname: "VAULT-2", role: .attention, readMBs: 58, text: "All copied. Reset pending, then second copy")),
    (["expansion"], Note(nickname: "VAULT", role: .keep, readMBs: 258, writeMBs: 218, text: "Archive: the main copy of everything")),
    (["sabrent"], Note(nickname: "RETIRE", role: .retire, readMBs: 227, writeMBs: 135, text: "Drops off USB. Do not trust")),
    (["transcend"], Note(nickname: "ABLETON", role: .attention, text: "Music projects. Check a copy exists")),
]

struct Inventory {
    var devices: [Device] = []      // connected first, then remembered-but-unplugged
    var scannedAt = Date()
}

enum Scanner {
    static func scan(forceSmart: Bool = false) -> [Device] {
        var devs = HardwareScanner.devices()
        let vols = VolumeScanner.volumesByDisk()
        for i in devs.indices {
            devs[i].volumes = devs[i].disks.flatMap { vols[$0] ?? [] }
            if devs[i].id.lowercased().contains("drobo") || devs[i].model.lowercased().contains("drobo") { Drobo.apply(to: &devs[i]) }
        }
        let smart = Smart.read(force: forceSmart)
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
    @Published var selection: String?
    @Published var banner: String?
    @Published var loading = true
    @Published var search = ""
    @Published var jobs: [CopyJob] = []
    @Published var busy: [String: String] = [:]     // device or volume id -> what is running on it
    @Published var message: String?                 // result of the last action, shown as an alert

    /// Devices matching the search box (name, model, tag, volume name).
    var visible: [Device] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return inventory.devices }
        return inventory.devices.filter { d in
            ([name(d), d.model, d.vendor, note(d).text] + (note(d).tags ?? []) + d.volumes.flatMap { [$0.name, $0.fs] + volumeTags($0) })
                .contains { $0.lowercased().contains(q) }
        }
    }

    func volumeTags(_ v: Volume) -> [String] { file.volumeTags?[v.key] ?? [] }
    func setVolumeTags(_ v: Volume, _ tags: [String]) {
        var all = file.volumeTags ?? [:]
        all[v.key] = tags.isEmpty ? nil : tags
        file.volumeTags = all
        save()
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
        busy[v.id] = on ? "Mounting" : "Unmounting"
        Task {
            let e = await DiskOps.run(on ? .mount : .unmount, bsd: v.id)
            busy[v.id] = nil
            if let e { message = "\(v.name): \(e)" }
            refresh()
        }
    }

    func eject(_ d: Device) {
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
        if !d.connected { return "Not plugged in." }
        if !d.alerts.isEmpty || d.bays.contains(where: { !$0.ok }) || note(d).role == .retire || (d.smart ?? []).contains(where: { $0.verdict == "failed" }) { return "This drive is flagged as failing; not testing it." }
        if speedTestVolume(d) == nil { return "No mounted, writable volume with 6 GB free." }
        return nil
    }

    private func speedTestVolume(_ d: Device) -> String? {
        for v in d.volumes {
            guard let m = v.mount else { continue }
            let dir = m == "/" ? NSTemporaryDirectory() : m
            let free = (try? URL(fileURLWithPath: dir).resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity) ?? 0
            if access(dir, W_OK) == 0 && free > 6 << 30 { return dir }
        }
        return nil
    }

    func speedTest(_ d: Device) {
        guard speedTestBlock(d) == nil, let dir = speedTestVolume(d) else { return }
        busy[d.id] = "Speed test starting"
        let id = d.id
        Task.detached(priority: .userInitiated) {
            do {
                let r = try Benchmark.run(directory: dir) { phase, f in
                    Task { @MainActor in self.busy[id] = "\(phase) \(Int(f * 100))%" }
                }
                await MainActor.run {
                    self.setNote(id) { $0.readMBs = r.readMBs.rounded(); $0.writeMBs = r.writeMBs.rounded(); $0.speedTestedAt = Date() }
                    self.busy[id] = nil
                }
            } catch {
                await MainActor.run { self.busy[id] = nil; self.message = "Speed test failed: \(error.localizedDescription)" }
            }
        }
    }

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
        if let d = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(NotesFile.self, from: d) { file = f }
        watch()
        refresh()
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in Task { @MainActor in self?.refresh() } }
    }

    func note(_ d: Device) -> Note { file.notes[d.id] ?? Note() }
    func name(_ d: Device) -> String { let n = note(d).nickname; return n.isEmpty ? d.model : n }

    func setNote(_ id: String, _ change: (inout Note) -> Void) {
        var n = file.notes[id] ?? Note()
        change(&n)
        file.notes[id] = n
        save()
    }

    func forget(_ id: String) {
        file.lastSeen[id] = nil; file.notes[id] = nil
        inventory.devices.removeAll { $0.id == id }
        if selection == id { selection = nil }
        save()
    }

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
            await MainActor.run { self.apply(live) }
        }
    }

    private func apply(_ live: [Device]) {
        let before = Set(inventory.devices.filter(\.connected).map(\.id))
        let now = Set(live.map(\.id))
        for d in live {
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
            let gone = before.subtracting(now), came = now.subtracting(before)
            let label = { (ids: Set<String>) in ids.compactMap { id in (live + offline).first { $0.id == id } }.map(self.name).joined(separator: ", ") }
            if !gone.isEmpty { banner = "Unplugged: \(label(gone))" } else if !came.isEmpty { banner = "Plugged in: \(label(came))" }
        }
        inventory = Inventory(devices: live + offline, scannedAt: Date())
        loading = false
        save()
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
        DASessionSetDispatchQueue(s, .main)
    }
}
