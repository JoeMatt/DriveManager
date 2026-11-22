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
    static func scan() -> [Device] {
        var devs = HardwareScanner.devices()
        let vols = VolumeScanner.volumesByDisk()
        for i in devs.indices {
            devs[i].volumes = devs[i].disks.flatMap { vols[$0] ?? [] }
            if devs[i].id.lowercased().contains("drobo") || devs[i].model.lowercased().contains("drobo") { Drobo.apply(to: &devs[i]) }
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

    func refresh() {
        Task.detached(priority: .userInitiated) {
            let live = Scanner.scan()
            await MainActor.run { self.apply(live) }
        }
    }

    private func apply(_ live: [Device]) {
        let before = Set(inventory.devices.filter(\.connected).map(\.id))
        let now = Set(live.map(\.id))
        for d in live {
            if file.notes[d.id] == nil {
                let hay = ([d.model, d.vendor, d.id] + d.volumes.map(\.name)).joined(separator: " ").lowercased()
                file.notes[d.id] = seeds.first { $0.match.contains { hay.contains($0) } }?.note ?? Note()
            }
            file.lastSeen[d.id] = d
        }
        let offline = file.lastSeen.values.filter { !now.contains($0.id) }.map { d -> Device in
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
