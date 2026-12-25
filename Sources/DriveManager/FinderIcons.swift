import AppKit
import CryptoKit
import SwiftUI

// Live Finder icons: a volume's icon in Finder drawn by Drive Manager from what it knows about
// the drive (a picture of the hardware, free space, tags, connection, speed, health) and redrawn
// when that changes.
//
// A volume's icon is a file on the volume itself (`.VolumeIcon.icns` plus a flag on its root), so
// this writes to the volume. The rules that follow from that:
//   - Off unless turned on, one volume at a time.
//   - An icon the volume already had is kept in Application Support and put back when the
//     setting is turned off.
//   - Before every rewrite the file is compared with the one written last. If it differs,
//     someone else changed the icon: the setting turns itself off and the icon is left alone.
//   - Taking the icon off again is a write as well and follows the same rules.
//   - Nothing is written to a read-only volume, the startup volume, a Time Machine volume, a disk
//     image, a file system that cannot carry an icon, or a drive flagged as failing.
//   - A change of free space or health alone is written at most once every ten minutes. Free
//     space only moves when something else wrote to the disk, so this does not wake a sleeping one.

/// What one volume's Finder icon shows. Saved per volume in notes.json.
struct VolumeIconSettings: Codable, Hashable {
    var enabled = false
    var hardware = true
    var space = true
    var tags = true
    var connection = true
    var linkSpeed = true
    var measuredSpeed = false
    var health = false

    init() {}

    /// Every key is optional, so a file from a version with fewer options still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = VolumeIconSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? base.enabled
        hardware = try c.decodeIfPresent(Bool.self, forKey: .hardware) ?? base.hardware
        space = try c.decodeIfPresent(Bool.self, forKey: .space) ?? base.space
        tags = try c.decodeIfPresent(Bool.self, forKey: .tags) ?? base.tags
        connection = try c.decodeIfPresent(Bool.self, forKey: .connection) ?? base.connection
        linkSpeed = try c.decodeIfPresent(Bool.self, forKey: .linkSpeed) ?? base.linkSpeed
        measuredSpeed = try c.decodeIfPresent(Bool.self, forKey: .measuredSpeed) ?? base.measuredSpeed
        health = try c.decodeIfPresent(Bool.self, forKey: .health) ?? base.health
    }

    struct Option { var title: String; var help: String; var path: WritableKeyPath<VolumeIconSettings, Bool> }

    static var options: [Option] {
        [
            Option(title: "Photo of the hardware", help: "Your own photo or the bundled product shot. Off, or when there is no photo: a drawn drive.", path: \.hardware),
            Option(title: "Free space", help: "A bar of how full the volume is, and how much is free.", path: \.space),
            Option(title: "Tags", help: "The drive's and the volume's tags, as pills.", path: \.tags),
            Option(title: "Connection type", help: "USB, Thunderbolt or internal.", path: \.connection),
            Option(title: "Link speed", help: "The speed the cable link negotiated, for example 10 Gb/s.", path: \.linkSpeed),
            Option(title: "Measured speed", help: "The read speed from the last speed test.", path: \.measuredSpeed),
            Option(title: "Health", help: "A green, amber or red border and light, as in the window.", path: \.health),
        ]
    }
}

/// Everything drawn on one icon. Two equal values draw the same icon, so this is also what
/// decides whether the icon on the volume is out of date.
struct FinderIconContent: Codable, Hashable {
    enum Health: String, Codable { case ok, warn, bad }

    var model: String
    var nickname: String
    var generic: GenericIcon
    var hardware: Bool
    var usedPercent: Int?
    var free: String?
    var tags: [String] = []
    var connection: String?
    var link: String?
    var measured: String?
    var health: Health?

    /// The parts that change only when someone edits something: not free space, not health.
    var settled: FinderIconContent {
        var c = self
        c.usedPercent = nil; c.free = nil; c.health = nil
        return c
    }

    static func make(device: Device, note: Note, volumeTags: [String], settings: VolumeIconSettings, free: Int64?, total: Int64?) -> FinderIconContent {
        var c = FinderIconContent(model: device.model, nickname: note.nickname, generic: GenericIcon.of(device), hardware: settings.hardware)
        if settings.space, let free, let total, total > 0 {
            let used = 1 - Double(max(0, free)) / Double(total)
            c.usedPercent = min(100, max(0, Int((used * 100).rounded())))
            c.free = fmtBytes(max(0, free))
        }
        if settings.tags { c.tags = addingTags(((note.tags ?? []) + volumeTags).joined(separator: ","), to: []) }
        if settings.connection, !device.bus.isEmpty, device.bus != "?" { c.connection = device.bus }
        if settings.linkSpeed { c.link = fmtLink(device.linkBps) }
        if settings.measuredSpeed, let r = note.readMBs {
            c.measured = r >= 1000 ? String(format: "%.1f GB/s", r / 1000) : String(format: "%.0f MB/s", r)
        }
        if settings.health {
            let color = device.health(note)
            c.health = color == Palette.bad ? .bad : color == Palette.warn ? .warn : .ok
        }
        return c
    }

    var connectionSymbol: String {
        switch connection {
        case "USB": "cable.connector"
        case "Thunderbolt": "bolt.fill"
        case "Internal": "internaldrive.fill"
        default: "externaldrive.fill"
        }
    }
}

/// Where and when an icon may be written. No file access here apart from `writable`.
enum FinderIconRules {
    static let fileSystems: Set<String> = ["APFS", "HFS+", "exFAT", "FAT"]
    /// Shortest time between two rewrites caused only by free space or health.
    static let liveInterval: TimeInterval = 600
    /// How long to leave a volume alone after a write failed.
    static let retryInterval: TimeInterval = 600

    static func failing(_ d: Device, _ note: Note) -> Bool {
        !d.alerts.isEmpty || d.bays.contains { !$0.ok } || note.role == .retire || (d.smart ?? []).contains { $0.verdict == "failed" }
    }

    /// Why this volume's icon is not written now, or nil.
    static func block(volume v: Volume, device d: Device, failing: Bool, writable: Bool, timeMachine: Bool = false) -> String? {
        guard d.connected else { return "Not plugged in." }
        guard let mount = v.mount else { return "Not mounted. The icon is drawn when the volume is mounted." }
        if mount == "/" || mount == "/System/Volumes/Data" { return "The startup volume keeps its own icon." }
        if v.roles.contains("Backup") || timeMachine { return "Time Machine volumes are left alone." }
        if d.bus == diskImageBus { return "Disk images are left alone." }
        guard fileSystems.contains(v.fs) else { return "\(v.fs) volumes cannot carry a custom icon." }
        guard writable else { return "Read-only. The icon is a file on the volume, so it cannot be written." }
        if failing { return "This drive is flagged as failing; not writing to it." }
        return nil
    }

    /// True for an HFS+ Time Machine destination, which has no APFS role to go by: it holds the
    /// backup database at its root.
    static func timeMachine(_ mount: String) -> Bool {
        FileManager.default.fileExists(atPath: (mount as NSString).appendingPathComponent("Backups.backupdb"))
    }

    static func writable(_ mount: String) -> Bool {
        var s = statfs()
        guard statfs(mount, &s) == 0, s.f_flags & UInt32(MNT_RDONLY) == 0 else { return false }
        return access(mount, W_OK) == 0
    }

    /// Whether the icon on the volume should be redrawn. `drawn` is what is there now.
    static func due(_ content: FinderIconContent, drawn: FinderIconContent?, writtenAt: Date?, now: Date = Date()) -> Bool {
        guard let drawn, let writtenAt else { return true }
        if drawn == content { return false }
        if drawn.settled != content.settled { return true }
        return now.timeIntervalSince(writtenAt) >= liveInterval
    }
}

// MARK: Drawing

/// The icon, designed on a 1024 point canvas. Small sizes drop the text: at 16 to 64 pixels the
/// icon is the picture and the space bar, at 128 and 256 the free space is added in large type,
/// and from 512 up everything that is turned on is shown.
struct FinderIconArt: View {
    enum Detail {
        case small, medium, full
        static func forPixels(_ pixels: Int) -> Detail { pixels <= 64 ? .small : pixels <= 256 ? .medium : .full }
    }

    var content: FinderIconContent
    var picture: NSImage?
    var detail = Detail.full

    private var accent: Color? {
        switch content.health {
        case .ok?: Palette.ok
        case .warn?: Palette.warn
        case .bad?: Palette.bad
        case nil: nil
        }
    }

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: 150, style: .continuous)
        ZStack {
            tile.fill(LinearGradient(colors: [Color(red: 0.17, green: 0.21, blue: 0.26), Palette.bg], startPoint: .top, endPoint: .bottom))
            tile.strokeBorder(accent ?? Color.white.opacity(0.22), lineWidth: accent == nil ? 8 : detail == .small ? 36 : 16)
            layout.padding(detail == .small ? 76 : 62)
        }
        .frame(width: 824, height: 824)
        .shadow(color: .black.opacity(0.4), radius: 20, y: 12)
        .frame(width: 1024, height: 1024)
    }

    @ViewBuilder private var layout: some View {
        switch detail {
        case .small:
            VStack(spacing: 44) {
                pictureCard
                if let p = content.usedPercent { bar(p, height: 130) }
            }
        case .medium:
            VStack(spacing: 30) {
                pictureCard
                if let free = content.free {
                    Text(free + " free").font(.system(size: 112, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.5)
                }
                if let p = content.usedPercent { bar(p, height: 84) }
            }
        case .full:
            VStack(spacing: 26) {
                if content.connection != nil || content.link != nil || content.measured != nil || content.health != nil { topRow }
                HStack(spacing: 34) {
                    pictureCard
                    if let free = content.free {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(free).font(.system(size: 108, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                                .lineLimit(1).minimumScaleFactor(0.5)
                            Text("free").font(.system(size: 58, weight: .semibold, design: .rounded)).foregroundStyle(Palette.dim)
                            if let p = content.usedPercent {
                                Text("\(p)% used").font(.system(size: 46, weight: .semibold, design: .rounded))
                                    .foregroundStyle(p > 90 ? Palette.bad : Palette.dim).padding(.top, 10)
                            }
                        }
                        .frame(width: 330, alignment: .leading)
                    }
                }
                if let p = content.usedPercent { bar(p, height: 58) }
                if !content.tags.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        pills(3)
                        pills(2)
                        pills(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var pictureCard: some View {
        Group {
            if content.hardware, let picture {
                Image(nsImage: picture).resizable().interpolation(.high).scaledToFit().padding(26)
            } else {
                GenericIconView(icon: content.generic).padding(30)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 72, style: .continuous))
    }

    private func bar(_ percent: Int, height: CGFloat) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.black.opacity(0.6))
                Capsule().fill(percent > 90 ? Palette.bad : Palette.blue)
                    .frame(width: max(height, g.size.width * CGFloat(percent) / 100))
            }
        }
        .frame(height: height)
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.28), lineWidth: 4))
    }

    private func chip(_ symbol: String, _ text: String, _ color: Color) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 44, weight: .bold))
            Text(text).font(.system(size: 46, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 26).frame(height: 86)
        .background(Palette.line, in: Capsule())
    }

    private var topRow: some View {
        HStack(spacing: 16) {
            if content.connection != nil || content.link != nil {
                chip(content.connectionSymbol, [content.connection, content.link].compactMap { $0 }.joined(separator: " "), .white)
            }
            Spacer(minLength: 0)
            if let measured = content.measured { chip("speedometer", measured, Palette.ok) }
            if let accent { Circle().fill(accent).frame(width: 58, height: 58).shadow(color: accent, radius: 14) }
        }
        .frame(height: 86)
    }

    private func pills(_ count: Int) -> some View {
        HStack(spacing: 14) {
            ForEach(Array(content.tags.prefix(count)), id: \.self) { tag in
                Text("#" + tag).lineLimit(1).foregroundStyle(Palette.blue)
                    .padding(.horizontal, 24).frame(height: 80)
                    .background(Palette.line, in: Capsule())
            }
            if content.tags.count > count {
                Text("+\(content.tags.count - count)").foregroundStyle(Palette.dim)
            }
        }
        .font(.system(size: 44, weight: .semibold, design: .monospaced))
    }
}

/// The icon at a size in the window. Shows the largest Finder sizes' drawing.
struct FinderIconPreview: View {
    var content: FinderIconContent
    var size: CGFloat = 128
    var body: some View {
        FinderIconArt(content: content, picture: FinderIconRenderer.picture(for: content))
            .frame(width: 1024, height: 1024)
            .scaleEffect(size / 1024)
            .frame(width: size, height: size)
    }
}

@MainActor
enum FinderIconRenderer {
    /// Every size Finder asks for: 16, 32, 128, 256 and 512 points, each also at double density.
    static let pixelSizes = [16, 32, 64, 128, 256, 512, 1024]

    static func picture(for content: FinderIconContent) -> NSImage? {
        content.hardware ? Artwork.image(model: content.model, nickname: content.nickname) : nil
    }

    /// The icon at one pixel size, drawn for that size rather than scaled down from the largest.
    static func bitmap(_ content: FinderIconContent, pixels: Int) -> NSBitmapImageRep? {
        let art = FinderIconArt(content: content, picture: picture(for: content), detail: .forPixels(pixels))
        let renderer = ImageRenderer(content: art)
        renderer.scale = CGFloat(pixels) / 1024
        guard let cg = renderer.cgImage else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = NSSize(width: pixels, height: pixels)
        return rep
    }

    /// One image holding every size, which is what the icon file is made from.
    static func image(_ content: FinderIconContent) -> NSImage? {
        let image = NSImage(size: NSSize(width: 1024, height: 1024))
        for pixels in pixelSizes {
            guard let rep = bitmap(content, pixels: pixels) else { return nil }
            image.addRepresentation(rep)
        }
        return image
    }
}

// MARK: Writing to the volume

/// What Drive Manager remembers about an icon it wrote.
struct FinderIconRecord: Codable {
    var drawn: FinderIconContent
    var writtenAt: Date
    /// SHA-256 of the icon file as written, to notice an icon changed by someone else.
    var fileHash: String
    /// The volume had its own custom icon, which is kept in `FinderIconFiles.backup`.
    var hadOwnIcon: Bool
}

enum FinderIconFiles {
    static let iconName = ".VolumeIcon.icns"
    static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("DriveManager/finder-icons")
    private static let records = directory.appendingPathComponent("icons.json")

    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// Where a volume's own icon is kept while Drive Manager's is on it.
    static func backup(_ key: String) -> URL {
        directory.appendingPathComponent(String(hash(Data(key.utf8)).prefix(24)) + ".icns")
    }

    static func load() -> [String: FinderIconRecord] {
        guard let data = try? Data(contentsOf: records) else { return [:] }
        return (try? JSONDecoder().decode([String: FinderIconRecord].self, from: data)) ?? [:]
    }

    static func save(_ all: [String: FinderIconRecord]) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(all) { try? data.write(to: records, options: .atomic) }
    }
}

/// The file work, which can wait on a disk spinning up and so runs off the main thread.
enum FinderIconWriter {
    enum Outcome: Equatable {
        case written(hash: String, backedUp: Bool)
        case removed
        /// The icon on the volume is not the one written last. Nothing was touched.
        case changedOutside
        case failed(String)
    }

    private static func file(_ mount: String) -> URL { URL(fileURLWithPath: mount).appendingPathComponent(FinderIconFiles.iconName) }

    /// Puts `image` on the volume. `expecting` is the hash of the icon written last time, or nil
    /// the first time, when an icon the volume already has is copied to `backup` first.
    static func write(_ image: NSImage, mount: String, expecting: String?, backup: URL) -> Outcome {
        let current: Data?
        do { current = try read(mount) } catch { return .failed("The volume's icon could not be read, so it was left alone.") }
        var backedUp = false, copiedNow = false
        if let expecting {
            guard let current, FinderIconFiles.hash(current) == expecting else { return .changedOutside }
        } else if let kept = try? Data(contentsOf: backup) {
            // An earlier first write got as far as changing the icon but was not recorded. The
            // copy made then is the volume's own icon (empty: it had none); what is on the
            // volume now is not, so the copy is not replaced.
            backedUp = !kept.isEmpty
        } else {
            // Kept before anything changes, so a write that half succeeds can still be undone.
            do {
                try FileManager.default.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
                try (current ?? Data()).write(to: backup, options: .atomic)
                backedUp = current != nil
                copiedNow = true
            } catch {
                return .failed("Could not keep a copy of the icon the volume already has, so it was left alone.")
            }
        }
        guard NSWorkspace.shared.setIcon(image, forFile: mount, options: []) else {
            // Nothing on the volume changed. A copy from an earlier attempt stays: that attempt did.
            if copiedNow, (try? read(mount)) == current { try? FileManager.default.removeItem(at: backup) }
            return .failed("macOS would not write the icon to this volume.")
        }
        guard let written = try? read(mount) else {
            return .failed("The icon was set but its file could not be read back.")
        }
        if expecting == nil, !backedUp { try? FileManager.default.removeItem(at: backup) }
        return .written(hash: FinderIconFiles.hash(written), backedUp: backedUp)
    }

    /// The icon file's bytes, or nil when the volume has none. Throws when there is one that
    /// cannot be read, which is not the same as someone having removed it.
    private static func read(_ mount: String) throws -> Data? {
        let url = file(mount)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    /// Takes the icon off again: the volume's own icon goes back when there was one, byte for
    /// byte, and otherwise the volume returns to the standard icon.
    static func remove(mount: String, expecting: String, backup: URL?) -> Outcome {
        let current: Data?
        do { current = try read(mount) } catch { return .failed("The volume's icon could not be read, so it was left as it is.") }
        guard let current, FinderIconFiles.hash(current) == expecting else { return .changedOutside }
        if let backup {
            // The volume had its own icon. If the copy cannot be read, keep everything as it is
            // so this can be tried again, rather than clearing the icon and forgetting the copy.
            guard let original = try? Data(contentsOf: backup) else {
                return .failed("The copy of the volume's own icon could not be read, so the icon was left as it is.")
            }
            // setIcon sets the flag and tells Finder; the original bytes then replace its re-encoding.
            guard let image = NSImage(data: original), NSWorkspace.shared.setIcon(image, forFile: mount, options: []) else {
                return .failed("Could not put the volume's own icon back.")
            }
            do { try original.write(to: file(mount)) } catch { return .failed("Could not put the volume's own icon back: \(error.localizedDescription)") }
            try? FileManager.default.removeItem(at: backup)
        } else {
            guard NSWorkspace.shared.setIcon(nil, forFile: mount, options: []) else { return .failed("macOS would not remove the icon from this volume.") }
        }
        return .removed
    }
}

/// Carries an image to the thread that writes it. The image is not touched again on this side.
private struct Handoff<Value>: @unchecked Sendable { let value: Value }

extension Store {
    // MARK: Settings

    func iconSettings(_ v: Volume) -> VolumeIconSettings {
        if let machine = v.machine { return group(machine)?.inventory.volumeIcons?[v.key] ?? VolumeIconSettings() }
        return file.volumeIcons?[v.key] ?? VolumeIconSettings()
    }

    func setIconSettings(_ v: Volume, _ settings: VolumeIconSettings) {
        if v.machine != nil { remoteSetIconSettings(v, settings); return }
        var all = file.volumeIcons ?? [:]
        all[v.key] = settings == VolumeIconSettings() ? nil : settings
        file.volumeIcons = all.isEmpty ? nil : all
        saveFile()
        // Asked for just now, so an earlier failure does not hold it back.
        iconRetry[v.key] = nil
        setIconStatus(v.key, nil)
        updateFinderIcons()
    }

    /// False for a volume on a paired Mac whose Drive Manager is too old to draw icons.
    func iconsSupported(_ v: Volume) -> Bool {
        guard let machine = v.machine else { return true }
        return group(machine)?.inventory.volumeIcons != nil
    }

    func iconBlock(_ v: Volume, on d: Device) -> String? {
        if let machine = v.machine { return group(machine)?.inventory.iconBlocks?[v.key] }
        return FinderIconRules.block(volume: v, device: d, failing: FinderIconRules.failing(d, note(d)),
                                     writable: v.mount.map(FinderIconRules.writable) ?? false,
                                     timeMachine: v.mount.map(FinderIconRules.timeMachine) ?? false)
    }

    /// The last thing that went wrong with this volume's icon, if anything.
    func iconStatusText(_ v: Volume) -> String? {
        if let machine = v.machine { return group(machine)?.inventory.iconStatus?[v.key] }
        return iconStatus[v.key]
    }

    func iconContent(_ d: Device, _ v: Volume, _ settings: VolumeIconSettings) -> FinderIconContent {
        var free = v.used.map { v.size - $0 }, total: Int64? = v.size
        if v.machine == nil, let mount = v.mount,
           let values = try? URL(fileURLWithPath: mount).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
           let capacity = values.volumeTotalCapacity, let available = values.volumeAvailableCapacity {
            free = Int64(available); total = Int64(capacity)
        }
        return FinderIconContent.make(device: d, note: note(d), volumeTags: volumeTags(v), settings: settings, free: free, total: total)
    }

    private func setIconStatus(_ key: String, _ text: String?) {
        if iconStatus[key] != text { iconStatus[key] = text }
    }

    // MARK: Keeping the icons on this Mac's volumes up to date

    /// After an edit that an icon may show (a tag, a nickname, a speed): redraw shortly, once.
    func updateFinderIconsSoon() {
        guard !(file.volumeIcons ?? [:]).isEmpty else { return }
        iconsPending?.cancel()
        iconsPending = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { updateFinderIcons() }
        }
    }

    /// Writes every icon that is turned on and out of date, and takes off the ones turned off.
    /// Called after each scan. Does nothing, and reads nothing, when no volume uses the feature.
    func updateFinderIcons() {
        guard !(file.volumeIcons ?? [:]).isEmpty || !iconRecords.isEmpty else { return }
        let now = Date()
        for d in inventory.devices where d.connected {
            for v in d.volumes {
                let key = v.key
                guard let mount = v.mount, !iconWriting.contains(key) else { continue }
                let settings = iconSettings(v)
                let record = iconRecords[key]
                if let wait = iconRetry[key], wait > now { continue }
                guard settings.enabled else {
                    // Taking an icon off is a write too, so it waits for the same conditions.
                    if let record, iconBlock(v, on: d) == nil { removeIcon(key: key, mount: mount, record: record) }
                    continue
                }
                guard iconBlock(v, on: d) == nil else { continue }
                let content = iconContent(d, v, settings)
                guard FinderIconRules.due(content, drawn: record?.drawn, writtenAt: record?.writtenAt, now: now) else { continue }
                writeIcon(key: key, mount: mount, content: content, record: record)
            }
        }
    }

    private func writeIcon(key: String, mount: String, content: FinderIconContent, record: FinderIconRecord?) {
        guard let image = FinderIconRenderer.image(content) else {
            iconRetry[key] = Date().addingTimeInterval(FinderIconRules.retryInterval)
            setIconStatus(key, "Could not draw the icon.")
            return
        }
        iconWriting.insert(key)
        let handoff = Handoff(value: image), expecting = record?.fileHash, backup = FinderIconFiles.backup(key)
        Task {
            let outcome = await Task.detached(priority: .utility) {
                FinderIconWriter.write(handoff.value, mount: mount, expecting: expecting, backup: backup)
            }.value
            iconWriting.remove(key)
            switch outcome {
            case .written(let hash, let backedUp):
                iconRecords[key] = FinderIconRecord(drawn: content, writtenAt: Date(), fileHash: hash, hadOwnIcon: record?.hadOwnIcon ?? backedUp)
                FinderIconFiles.save(iconRecords)
                setIconStatus(key, nil)
            case .changedOutside:
                handOff(key)
            case .failed(let why):
                iconRetry[key] = Date().addingTimeInterval(FinderIconRules.retryInterval)
                setIconStatus(key, why)
            case .removed:
                break
            }
        }
    }

    private func removeIcon(key: String, mount: String, record: FinderIconRecord) {
        iconWriting.insert(key)
        let backup = record.hadOwnIcon ? FinderIconFiles.backup(key) : nil
        Task {
            let outcome = await Task.detached(priority: .utility) {
                FinderIconWriter.remove(mount: mount, expecting: record.fileHash, backup: backup)
            }.value
            iconWriting.remove(key)
            switch outcome {
            case .removed, .changedOutside:
                // Changed by someone else since: the icon is theirs now and stays. The copy of
                // the older icon goes with the record, or a later first write would take it for
                // the volume's own and put it back over theirs.
                if outcome == .changedOutside { try? FileManager.default.removeItem(at: FinderIconFiles.backup(key)) }
                iconRecords[key] = nil
                FinderIconFiles.save(iconRecords)
                setIconStatus(key, nil)
            case .failed(let why):
                iconRetry[key] = Date().addingTimeInterval(FinderIconRules.retryInterval)
                setIconStatus(key, why)
            case .written:
                break
            }
        }
    }

    /// The icon on the volume is no longer the one written here. Stop managing it.
    private func handOff(_ key: String) {
        iconRecords[key] = nil
        FinderIconFiles.save(iconRecords)
        try? FileManager.default.removeItem(at: FinderIconFiles.backup(key))
        if var settings = file.volumeIcons?[key] {
            settings.enabled = false
            file.volumeIcons?[key] = settings
            saveFile()
        }
        setIconStatus(key, "The icon was changed outside Drive Manager, so it is left as it is and live updates are off for this volume.")
    }

    // MARK: A paired Mac's volumes

    func remoteSetIconSettings(_ v: Volume, _ settings: VolumeIconSettings) {
        guard let machine = v.machine, let index = remote.firstIndex(where: { $0.id == machine }) else { return }
        var icons = remote[index].inventory.volumeIcons ?? [:]
        icons[v.key] = settings
        remote[index].inventory.volumeIcons = icons
        remote[index].edited["icon:" + v.key] = Date()
        ask(machine, "setVolumeIcon", RemoteIconChange(key: v.key, settings: settings))
    }

    /// Why each volume's icon is not written now, for a paired Mac to show.
    func iconBlocks() -> [String: String] {
        var out: [String: String] = [:]
        for d in inventory.devices where d.connected {
            for v in d.volumes { out[v.key] = iconBlock(v, on: d) }
        }
        return out
    }
}

struct RemoteIconChange: Codable { var key: String; var settings: VolumeIconSettings }

// MARK: Settings in the detail panel

struct FinderIconControls: View {
    @EnvironmentObject var store: Store
    var device: Device
    var volume: Volume

    var body: some View {
        let settings = store.iconSettings(volume)
        VStack(alignment: .leading, spacing: 5) {
            if !store.iconsSupported(volume) {
                Text("Update Drive Manager on \(device.machineName ?? "that Mac") to set this volume's Finder icon.").foregroundStyle(Palette.dim)
            } else {
                Toggle("Live Finder icon", isOn: binding(\.enabled))
                    .toggleStyle(.checkbox).controlSize(.small)
                    .help("Draws this volume's icon in Finder from the choices below and keeps it up to date. The icon is a small file stored on the volume. An icon the volume already has is kept and put back when you turn this off.")
                if settings.enabled {
                    HStack(alignment: .top, spacing: 10) {
                        FinderIconPreview(content: store.iconContent(device, volume, settings), size: 112)
                            .help("The icon at Finder's largest sizes. Smaller sizes show the picture and the space bar only.")
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(VolumeIconSettings.options, id: \.title) { option in
                                Toggle(option.title, isOn: binding(option.path)).toggleStyle(.checkbox).controlSize(.small).help(option.help)
                            }
                        }
                    }
                    if let text = store.iconBlock(volume, on: device) ?? store.iconStatusText(volume) {
                        Text(text).foregroundStyle(Palette.warn).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func binding(_ path: WritableKeyPath<VolumeIconSettings, Bool>) -> Binding<Bool> {
        Binding(get: { store.iconSettings(volume)[keyPath: path] },
                set: { on in
                    var settings = store.iconSettings(volume)
                    settings[keyPath: path] = on
                    store.setIconSettings(volume, settings)
                })
    }
}

// MARK: Checks from the command line (used by CI)

@MainActor
enum FinderIconSamples {
    private static func content(_ model: String, _ generic: GenericIcon, hardware: Bool = true, used: Int? = nil, free: String? = nil,
                                tags: [String] = [], connection: String? = nil, link: String? = nil, measured: String? = nil,
                                health: FinderIconContent.Health? = nil) -> FinderIconContent {
        FinderIconContent(model: model, nickname: "", generic: generic, hardware: hardware, usedPercent: used, free: free, tags: tags,
                          connection: connection, link: link, measured: measured, health: health)
    }

    static let all: [(name: String, content: FinderIconContent)] = [
        ("Everything on", content("Expansion HDD", .hdd, used: 68, free: "1.2 TB", tags: ["archive", "backup", "photos"],
                                   connection: "USB", link: "5 Gb/s", measured: "258 MB/s", health: .ok)),
        ("Thunderbolt, one tag", content("Portable SSD X5", .nvme, used: 34, free: "660 GB", tags: ["scratch"],
                                          connection: "Thunderbolt", measured: "2.3 GB/s")),
        ("Nearly full, needs attention", content("Drobo 8D", .hdd, used: 94, free: "1.9 TB", tags: ["vault", "media", "time-machine", "old", "raw"],
                                                  connection: "Thunderbolt", health: .warn)),
        ("No photo: drawn drive", content("RTL9210 NVMe", .nvme, used: 51, free: "489 GB", tags: ["games"], connection: "USB", link: "10 Gb/s")),
        ("Photo and space only", content("SanDisk Extreme 55AE", .sataSSD, used: 12, free: "880 GB")),
        ("Photo only", content("SABRENT DISK", .sataSSD)),
    ]

    private static func image(_ content: FinderIconContent, pixels: Int) -> NSImage? {
        guard let rep = FinderIconRenderer.bitmap(content, pixels: pixels) else { return nil }
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    private static func png(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }

    /// Draws the samples to `directory`: one sheet to look at, and the first sample at every size.
    static func write(to directory: String) -> Bool {
        let dir = URL(fileURLWithPath: directory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let large = all.map { ($0.name, image($0.content, pixels: 512)) }
        let sizes = FinderIconRenderer.pixelSizes.reversed().dropFirst().map { ($0, image(all[0].content, pixels: $0)) }
        let sheet = VStack(alignment: .leading, spacing: 28) {
            ForEach([0, 3], id: \.self) { start in
                HStack(spacing: 24) {
                    ForEach(start..<min(start + 3, large.count), id: \.self) { i in
                        VStack(spacing: 6) {
                            if let picture = large[i].1 { Image(nsImage: picture).resizable().interpolation(.high).frame(width: 400, height: 400) }
                            Text(large[i].0).font(.system(size: 20, weight: .medium)).foregroundStyle(.black)
                        }
                    }
                }
            }
            Text("\"\(all[0].name)\" at Finder's smaller sizes, each drawn for its size (pixels)").font(.system(size: 20, weight: .medium)).foregroundStyle(.black)
            HStack(alignment: .bottom, spacing: 40) {
                ForEach(0..<sizes.count, id: \.self) { i in
                    VStack(spacing: 6) {
                        if let picture = sizes[i].1 { Image(nsImage: picture).interpolation(.none).frame(width: CGFloat(sizes[i].0), height: CGFloat(sizes[i].0)) }
                        Text("\(sizes[i].0)").font(.system(size: 16)).foregroundStyle(.black)
                    }
                }
            }
        }
        .padding(40)
        .background(Color(white: 0.88))
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 1
        guard let picture = renderer.nsImage, let data = png(picture) else { return false }
        do {
            try data.write(to: dir.appendingPathComponent("sheet.png"))
            for pixels in FinderIconRenderer.pixelSizes {
                if let one = image(all[0].content, pixels: pixels), let data = png(one) {
                    try data.write(to: dir.appendingPathComponent("everything-\(pixels).png"))
                }
            }
        } catch { return false }
        return true
    }

    /// Runs the whole life of an icon on the volume mounted at `mount`, which must be a scratch
    /// volume: it gets its own icon first, then Drive Manager's over it, then its own back.
    /// With `keep`, a copy of Drive Manager's icon file is left there to inspect.
    static func selfTest(mount: String, keep: String?) -> Bool {
        let file = URL(fileURLWithPath: mount).appendingPathComponent(FinderIconFiles.iconName)
        let backup = FileManager.default.temporaryDirectory.appendingPathComponent("finder-icon-test-\(UUID().uuidString).icns")
        var passed = true
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok     " : "FAILED ", what); if !ok { passed = false } }

        guard let own = FinderIconRenderer.image(all[5].content), let first = FinderIconRenderer.image(all[0].content),
              let second = FinderIconRenderer.image(all[2].content) else { print("FAILED  could not draw the icons"); return false }

        check("the volume takes an icon of its own", NSWorkspace.shared.setIcon(own, forFile: mount, options: []))
        let original = try? Data(contentsOf: file)
        check("that icon is a file on the volume", original != nil)

        var hash = ""
        if case .written(let h, let backedUp) = FinderIconWriter.write(first, mount: mount, expecting: nil, backup: backup) {
            hash = h
            check("first write keeps the volume's own icon", backedUp && (try? Data(contentsOf: backup)) == original)
        } else { check("first write", false) }
        if case .written(let h, _) = FinderIconWriter.write(second, mount: mount, expecting: hash, backup: backup) {
            check("an update replaces the icon", h != hash)
            hash = h
        } else { check("update", false) }
        check("an icon changed by someone else is left alone", FinderIconWriter.write(first, mount: mount, expecting: "not-the-hash", backup: backup) == .changedOutside)
        check("and it is still the one written", (try? Data(contentsOf: file)).map(FinderIconFiles.hash) == hash)
        if let keep { try? FileManager.default.copyItem(at: file, to: URL(fileURLWithPath: keep)) }
        check("turning it off succeeds", FinderIconWriter.remove(mount: mount, expecting: hash, backup: backup) == .removed)
        check("the volume's own icon is back, byte for byte", original != nil && (try? Data(contentsOf: file)) == original)

        // A first write that changed the icon but was never recorded leaves its copy behind.
        // The next first write must keep that copy, not replace it with what is on the volume now.
        let marker = Data("the volume's own icon".utf8)
        try? marker.write(to: backup)
        if case .written(_, let backedUp) = FinderIconWriter.write(first, mount: mount, expecting: nil, backup: backup) {
            check("a copy left by an interrupted first write is not replaced", backedUp && (try? Data(contentsOf: backup)) == marker)
        } else { check("first write after an interrupted one", false) }
        try? FileManager.default.removeItem(at: backup)

        check("clearing the icon", NSWorkspace.shared.setIcon(nil, forFile: mount, options: []))
        if case .written(let h, let backedUp) = FinderIconWriter.write(first, mount: mount, expecting: nil, backup: backup) {
            check("a volume with no icon of its own has nothing to keep", !backedUp)
            var kept = false
            if case .failed = FinderIconWriter.remove(mount: mount, expecting: h, backup: backup.appendingPathExtension("missing")) { kept = true }
            check("a lost copy of the volume's own icon leaves the icon in place", kept && (try? Data(contentsOf: file)).map(FinderIconFiles.hash) == h)
            check("turning it off succeeds", FinderIconWriter.remove(mount: mount, expecting: h, backup: nil) == .removed)
            check("the icon file is gone", !FileManager.default.fileExists(atPath: file.path))
        } else { check("write to a volume with no icon", false) }
        return passed
    }
}
