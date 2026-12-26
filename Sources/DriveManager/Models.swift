import Foundation

/// One step on the cable path from the Mac to a drive (a port or a hub).
struct Hop: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var linkBps: Double?
    /// The fastest link this port or hub says it can run, when it says. Nil means not known.
    var maxBps: Double? = nil
    /// On a Mac port: what the cable plugged into it is rated for, when the cable has a chip that says.
    var cableBps: Double? = nil
}

struct Volume: Codable, Hashable, Identifiable {
    var id: String            // BSD name, e.g. disk8s1
    var name: String
    var fs: String            // APFS, HFS+, exFAT…
    var size: Int64
    var used: Int64?
    var mount: String?
    var container: String?    // APFS container disk, when shared
    var roles: [String] = []
    var disk: String          // physical whole disk it lives on
    var uuid: String?         // stable across replugging; used to key tags
    var machine: String? = nil   // the Mac it is plugged into, when that is not this one
    var key: String { uuid ?? name }
    /// Key for `Store.busy`: BSD names repeat from one Mac to the next.
    var busyKey: String { machine.map { id + "@" + $0 } ?? id }
}

struct SmartAttr: Codable, Hashable, Identifiable {
    var id: Int
    var name: String
    var display: String
    var value: Int? = nil       // normalised, higher is better
    var worst: Int? = nil
    var threshold: Int? = nil
    var raw: Int64? = nil
}

/// A drive's own self-test state and log (usbsmart 0.5.0 and later).
struct SelfTestState: Codable, Hashable {
    struct Entry: Codable, Hashable { var type: String; var result: String; var passed: Bool; var lifetimeHours: Int; var firstFailingLBA: UInt64? }
    var supported: Bool
    var running: Bool
    var percentRemaining: Int?
    var status: String
    var lastFailed: Bool
    var shortMinutes: Int?
    var longMinutes: Int?
    var log: [Entry]
    var ataErrorCount: Int?
}

/// An NVMe drive's health log, which it has in place of SMART attributes (usbsmart 0.6.0 and later).
struct NVMeHealth: Codable, Hashable {
    var criticalWarning: Int?
    var temperatureCelsius: Int?
    var availableSparePercent: Int?
    var spareThresholdPercent: Int?
    var percentageUsed: Int?
    var dataUnitsWritten: UInt64?      // units of 1000 sectors of 512 bytes
    var powerCycles: UInt64?
    var powerOnHours: UInt64?
    var unsafeShutdowns: UInt64?
    var mediaErrors: UInt64?
    var errorLogEntries: UInt64?

    /// The figures worth a line, most telling first.
    var summary: [String] {
        var out: [String] = []
        if let h = powerOnHours { out.append("\(h) h powered on") }
        if let t = temperatureCelsius { out.append("\(t) °C") }
        if let u = percentageUsed { out.append("\(u)% of rated life used") }
        if let s = availableSparePercent { out.append("spare \(s)%") }
        if let w = dataUnitsWritten { out.append("\(fmtBytes(Int64(clamping: w) &* 512_000)) written") }
        if let e = mediaErrors, e > 0 { out.append("\(e) media errors") }
        if let u = unsafeShutdowns { out.append("\(u) unsafe shutdowns") }
        return out
    }
}

/// What the Drobo tool says about the whole unit, beyond its bays.
struct DroboStatus: Codable, Hashable {
    var status: String?
    var firmware: String?
    var rebuilding: Bool?
    var blocksLeft: Int64?
    var dualRedundancy: Bool?
    var spinDownMinutes: Int?
    var temperatureC: Int?
    var uptimeSeconds: Int64?
    var fanLevels: [Int]?
}

/// SMART health for one disk, as read by the usbsmart tool.
struct SmartDisk: Codable, Hashable, Identifiable {
    var id: String { disk }
    var disk: String
    var model: String
    var verdict: String       // passed, failed, unknown
    var concerns: [String]
    var issues: [String]
    var attrs: [SmartAttr]
    var driveId: String? = nil      // usbsmart's stable id for the bare drive (a hash of its serial)
    var firmware: String? = nil
    var capacity: Int64? = nil
    var rotation: String? = nil
    var selfTest: SelfTestState? = nil
    var nvme: NVMeHealth? = nil
    func raw(_ id: Int) -> String? { attrs.first { $0.id == id }?.display }
    func num(_ id: Int) -> Int64 { attrs.first { $0.id == id }?.raw ?? 0 }
}

struct Bay: Codable, Hashable, Identifiable {
    var id: String
    var model: String
    var bytes: Int64
    var status: String
    var ok: Bool
}

struct Device: Codable, Hashable, Identifiable {
    var id: String            // stable key: survives replugging
    var model: String
    var vendor: String
    var serial: String?
    var media: String         // SSD, HDD, ?
    var bus: String           // Internal, Thunderbolt, USB, SCSI
    var linkBps: Double?
    /// The fastest USB speed the drive's own USB interface says it supports (see LinkSpeed.swift).
    /// It describes the enclosure's bridge chip, not the disk inside. Nil means not known.
    var maxLinkBps: Double? = nil
    /// The Thunderbolt links between the Mac and this drive, Mac side first. Nil when there are none.
    var tbLinks: [TBLink]? = nil
    var size: Int64
    var usedOverride: Int64?
    var disks: [String]
    var volumes: [Volume]
    var route: [Hop]          // root first: port, then hubs
    var bays: [Bay] = []
    var alerts: [String] = []
    var connected: Bool = true
    var smart: [SmartDisk]?
    var advice: String?       // the Drobo tool's reading of its recent history
    // Set only on a drive plugged into another Mac (see Remote.swift). `origin` is its id there.
    var machine: String? = nil
    var machineName: String? = nil
    var origin: String? = nil
    var drobo: DroboStatus? = nil

    var used: Int64? {
        if let usedOverride { return usedOverride }
        let known = volumes.compactMap(\.used)
        return known.isEmpty ? nil : known.reduce(0, +)
    }
    var freeFraction: Double? {
        guard let used, size > 0 else { return nil }
        return max(0, 1 - Double(used) / Double(size))
    }
}

enum Role: String, Codable, CaseIterable, Identifiable {
    case core, keep, portable, drawer, attention, retire, unset
    var id: String { rawValue }
    var label: String {
        switch self {
        case .core: "CORE"
        case .keep: "KEEP PLUGGED IN"
        case .portable: "PORTABLE"
        case .drawer: "DRAWER"
        case .attention: "NEEDS ATTENTION"
        case .retire: "RETIRE"
        case .unset: "NO ROLE YET"
        }
    }
}

/// What you tell the app about a drive. Everything else is read from the system.
struct Note: Codable, Hashable {
    var nickname: String = ""
    var role: Role = .unset
    var readMBs: Double?
    var writeMBs: Double?
    var text: String = ""
    var tags: [String]?
    var speedTestedAt: Date?
    var ignored: Bool?        // hidden from every view until "Show ignored drives" is on
}

struct NotesFile: Codable {
    var notes: [String: Note] = [:]
    var lastSeen: [String: Device] = [:]
    var volumeTags: [String: [String]]?   // keyed by Volume.key
    var noAutoMount: [String]?            // Volume.key of volumes that must not mount by themselves
    var shares: [NetworkShare]?
    var volumeIcons: [String: VolumeIconSettings]?   // live Finder icons, keyed by Volume.key (FinderIcons.swift)
    var unmountLostShares: Bool?          // nil means yes: unmount an automatic share whose server went away
    var forceLostShares: Bool?            // nil means no: a lost share with files open stays mounted

    mutating func removeLegacyDiskImages() {
        // Older scans saved disk images without an interconnect under their fallback disk key.
        lastSeen = lastSeen.filter { _, device in
            !(device.bus == "?" && device.id.hasPrefix("disk:")
              && device.model.caseInsensitiveCompare("Apple Disk Image") == .orderedSame)
        }
    }
}

func parseTags(_ s: String) -> [String] {
    s.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespacesAndNewlines)).lowercased() }.filter { !$0.isEmpty }
}

/// `tags` with what was typed added at the end. A tag is kept once, in the place it first had.
func addingTags(_ typed: String, to tags: [String]) -> [String] {
    var out = tags
    for t in parseTags(typed) where !out.contains(t) { out.append(t) }
    return out
}

/// Tags to offer while typing: ones that start with the text first, then ones that contain it.
func tagSuggestions(for typed: String, known: [String], excluding: [String], limit: Int = 8) -> [String] {
    let q = parseTags(typed).last ?? ""
    let pool = Set(known).subtracting(excluding).sorted()
    guard !q.isEmpty else { return Array(pool.prefix(limit)) }
    return Array((pool.filter { $0.hasPrefix(q) } + pool.filter { !$0.hasPrefix(q) && $0.contains(q) }).prefix(limit))
}

func fmtBytes(_ b: Int64?) -> String {
    guard let b else { return "?" }
    let d = Double(b)
    if d >= 1e12 { return String(format: d >= 1e13 ? "%.0f TB" : "%.1f TB", d / 1e12) }
    if d >= 1e9 { return String(format: "%.0f GB", d / 1e9) }
    return String(format: "%.0f MB", d / 1e6)
}

func fmtLink(_ bps: Double?) -> String? {
    guard let bps else { return nil }
    if bps >= 1e9 { return String(format: "%g Gb/s", bps / 1e9) }
    return String(format: "%g Mb/s", bps / 1e6)
}
