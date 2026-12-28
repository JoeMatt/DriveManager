import AppKit
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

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
    var style = FinderIconStyle.card
    var accent = FinderIconAccent.auto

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
        // A look this version does not know, from a newer one on a paired Mac, falls back to the standard one.
        style = (try? c.decodeIfPresent(FinderIconStyle.self, forKey: .style)) ?? base.style
        accent = (try? c.decodeIfPresent(FinderIconAccent.self, forKey: .accent)) ?? base.accent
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
    /// Nil for the standard look, so icons drawn before there was a choice are still up to date.
    var style: FinderIconStyle?
    var accent: FinderIconAccent?
    /// Which picture file is drawn and when it was last changed, so a new photo redraws the
    /// icon. Nil for a bundled picture or none.
    var photo: String?

    /// The parts that change only when someone edits something: not free space, not health.
    var settled: FinderIconContent {
        var c = self
        c.usedPercent = nil; c.free = nil; c.health = nil
        return c
    }

    static func make(device: Device, note: Note, volumeTags: [String], settings: VolumeIconSettings, free: Int64?, total: Int64?) -> FinderIconContent {
        var c = FinderIconContent(model: device.model, nickname: note.nickname, generic: GenericIcon.of(device), hardware: settings.hardware)
        if settings.style != .card { c.style = settings.style }
        if settings.hardware { c.photo = Artwork.stamp(model: device.model, nickname: note.nickname) }
        if settings.accent != .auto { c.accent = settings.accent }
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
    static func block(volume v: Volume, device d: Device, failing: Bool, writable: Bool, timeMachine: Bool = false,
                      startupReady: Bool = false) -> String? {
        guard d.connected else { return "Not plugged in." }
        guard let mount = v.mount else { return "Not mounted. The icon is drawn when the volume is mounted." }
        if FinderIconStartup.isStartup(mount) {
            // Its icon file is not on the sealed system volume, so the checks below do not apply.
            guard startupReady else { return FinderIconStartup.setupNeeded }
            return failing ? "This drive is flagged as failing; not writing to it." : nil
        }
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

/// The overall look of an icon.
enum FinderIconStyle: String, Codable, CaseIterable, Identifiable {
    case modular, activity, dial, card, light, photo, ring
    var id: String { rawValue }
    /// The watch-face looks, drawn by `FinderIconWatchArt`.
    var watch: Bool { self == .modular || self == .activity || self == .dial }
    var title: String {
        switch self {
        case .modular: "Watch: Modular"
        case .activity: "Watch: Rings"
        case .dial: "Watch: Dial"
        case .card: "Dark card"
        case .light: "Light card"
        case .photo: "Photo"
        case .ring: "Gauge"
        }
    }
    var help: String {
        switch self {
        case .modular: "Black, with the free space in large numerals over a bar. Connection, link speed, health, speed and two tags around it."
        case .activity: "Black, with a ring of how full the volume is around the percentage. Connection, health and speeds in the corners."
        case .dial: "Black, with the picture inside an open gauge and the free space under it. Connection, health and speeds in the corners."
        case .card: "A dark tile with the picture, free space, connection, speed and tags."
        case .light: "The same layout on a light tile."
        case .photo: "The picture fills the icon, with the details on a strip along the bottom."
        case .ring: "A round gauge of how full the volume is around the picture. Shows space, connection and health; no tags or speeds."
        }
    }
}

/// The colour of the space bar or gauge. Over 90% full it is red whatever is chosen.
enum FinderIconAccent: String, Codable, CaseIterable, Identifiable {
    case auto, blue, green, orange, purple, pink, graphite
    var id: String { rawValue }
    var title: String { self == .auto ? "Standard" : rawValue.capitalized }
    var color: Color {
        switch self {
        case .auto, .blue: Palette.blue
        case .green: Palette.ok
        case .orange: Color(red: 1.0, green: 0.58, blue: 0.16)
        case .purple: Palette.purple
        case .pink: Color(red: 1.0, green: 0.42, blue: 0.68)
        case .graphite: Color(white: 0.66)
        }
    }
}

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

    private var style: FinderIconStyle { content.style ?? .card }
    private var light: Bool { style == .light }
    private var ink: Color { light ? Color(white: 0.12) : .white }
    private var dim: Color { light ? Color(white: 0.4) : Palette.dim }
    private var chipFill: Color { light ? Color.black.opacity(0.09) : Palette.line }
    private var pillInk: Color { light ? Color(red: 0.05, green: 0.38, blue: 0.85) : Palette.blue }
    private var track: Color { light ? Color.black.opacity(0.16) : Color.black.opacity(0.6) }
    private var darkTile: LinearGradient {
        LinearGradient(colors: [Color(red: 0.17, green: 0.21, blue: 0.26), Palette.bg], startPoint: .top, endPoint: .bottom)
    }
    private var hasChips: Bool { content.connection != nil || content.link != nil || content.measured != nil || content.health != nil }

    private var healthColor: Color? {
        switch content.health {
        case .ok?: Palette.ok
        case .warn?: Palette.warn
        case .bad?: Palette.bad
        case nil: nil
        }
    }

    private func fill(_ percent: Int) -> Color { percent > 90 ? Palette.bad : (content.accent ?? .auto).color }
    private var borderWidth: CGFloat { healthColor == nil ? 8 : detail == .small ? 36 : 16 }

    var body: some View {
        Group {
            switch style {
            case .modular, .activity, .dial: FinderIconWatchArt(content: content, picture: picture, detail: detail, style: style)
            case .card, .light: card
            case .photo: photo
            case .ring: ring
            }
        }
        .overlay(alignment: .topLeading) {
            // At the sizes Finder shows on the desktop the older looks have no room for their
            // row of labels, so the connection type is a badge there.
            if detail == .medium, !style.watch, content.connection != nil {
                Image(systemName: content.connectionSymbol).font(.system(size: 92, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 176, height: 176).background(Color.black.opacity(0.72), in: Circle()).padding(34)
            }
        }
        .frame(width: 824, height: 824)
        .shadow(color: .black.opacity(0.4), radius: 20, y: 12)
        .frame(width: 1024, height: 1024)
    }

    // MARK: Dark and light card

    private var card: some View {
        let tile = RoundedRectangle(cornerRadius: 150, style: .continuous)
        return ZStack {
            if light {
                tile.fill(LinearGradient(colors: [Color(white: 0.98), Color(white: 0.83)], startPoint: .top, endPoint: .bottom))
            } else {
                tile.fill(darkTile)
            }
            tile.strokeBorder(healthColor ?? (light ? Color.black.opacity(0.18) : Color.white.opacity(0.22)), lineWidth: borderWidth)
            cardLayout.padding(detail == .small ? 76 : 62)
        }
    }

    @ViewBuilder private var cardLayout: some View {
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
                    Text(free + " free").font(.system(size: 112, weight: .heavy, design: .rounded)).foregroundStyle(ink)
                        .lineLimit(1).minimumScaleFactor(0.5)
                }
                if let p = content.usedPercent { bar(p, height: 84) }
            }
        case .full:
            VStack(spacing: 26) {
                if hasChips { topRow }
                HStack(spacing: 34) {
                    pictureCard
                    if let free = content.free {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(free).font(.system(size: 108, weight: .heavy, design: .rounded)).foregroundStyle(ink)
                                .lineLimit(1).minimumScaleFactor(0.5)
                            Text("free").font(.system(size: 58, weight: .semibold, design: .rounded)).foregroundStyle(dim)
                            if let p = content.usedPercent {
                                Text("\(p)% used").font(.system(size: 46, weight: .semibold, design: .rounded))
                                    .foregroundStyle(p > 90 ? Palette.bad : dim).padding(.top, 10)
                            }
                        }
                        .frame(width: 330, alignment: .leading)
                    }
                }
                if let p = content.usedPercent { bar(p, height: 58) }
                if !content.tags.isEmpty { pillRow }
            }
        }
    }

    // MARK: Photo

    private var photo: some View {
        let tile = RoundedRectangle(cornerRadius: 150, style: .continuous)
        let strip = content.usedPercent != nil || (detail == .full && !content.tags.isEmpty)
        return ZStack {
            tile.fill(Color.white)
            VStack(spacing: detail == .small ? 40 : 24) {
                if detail == .full, hasChips { topRow }
                pictureOnly.frame(maxWidth: .infinity, maxHeight: .infinity)
                if strip {
                    if detail == .small {
                        if let p = content.usedPercent { bar(p, height: 130) }
                    } else {
                        VStack(spacing: 22) {
                            if let free = content.free {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(free + " free").font(.system(size: detail == .medium ? 104 : 78, weight: .heavy, design: .rounded))
                                        .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.5)
                                    Spacer(minLength: 0)
                                    if detail == .full, let p = content.usedPercent {
                                        Text("\(p)%").font(.system(size: 60, weight: .bold, design: .rounded)).foregroundStyle(p > 90 ? Palette.bad : Palette.dim)
                                    }
                                }
                            }
                            if let p = content.usedPercent { bar(p, height: detail == .medium ? 76 : 50) }
                            if detail == .full, !content.tags.isEmpty { pillRow }
                        }
                        .padding(.horizontal, 44).padding(.vertical, 34)
                        .background(Color(red: 0.07, green: 0.09, blue: 0.11), in: RoundedRectangle(cornerRadius: 92, style: .continuous))
                    }
                }
            }
            .padding(detail == .small ? 70 : 44)
            tile.strokeBorder(healthColor ?? Color.black.opacity(0.2), lineWidth: borderWidth)
        }
    }

    // MARK: Gauge

    private var ring: some View {
        let width: CGFloat = detail == .small ? 124 : 78
        let inner = 824 - 2 * width - (detail == .small ? 40 : 56)
        return ZStack {
            Circle().fill(darkTile)
            Circle().strokeBorder(Color.white.opacity(0.13), lineWidth: width)
            if let p = content.usedPercent {
                Circle().inset(by: width / 2).trim(from: 0, to: max(0.02, CGFloat(p) / 100))
                    .stroke(fill(p), style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            pictureOnly.padding(inner * 0.17).frame(width: inner, height: inner).background(Color.white, in: Circle())
            if let healthColor { Circle().strokeBorder(healthColor, lineWidth: detail == .small ? 30 : 14) }
            if detail != .small, let free = content.free {
                Text(free).font(.system(size: detail == .medium ? 124 : 100, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 44).frame(height: detail == .medium ? 170 : 140)
                    .background(Color(red: 0.07, green: 0.09, blue: 0.11), in: Capsule())
                    .overlay(Capsule().strokeBorder(content.usedPercent.map(fill) ?? Color.white.opacity(0.3), lineWidth: 8))
                    .offset(y: 262)
            }
            if detail == .full, content.connection != nil {
                Image(systemName: content.connectionSymbol).font(.system(size: 76, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 168, height: 168)
                    .background(Color(red: 0.07, green: 0.09, blue: 0.11), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    // MARK: Parts

    @ViewBuilder private var pictureOnly: some View {
        if content.hardware, let picture {
            Image(nsImage: picture).resizable().interpolation(.high).scaledToFit()
        } else {
            GenericIconView(icon: content.generic)
        }
    }

    private var pictureCard: some View {
        pictureOnly.padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 72, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 72, style: .continuous).strokeBorder(Color.black.opacity(light ? 0.12 : 0), lineWidth: 4))
    }

    private func bar(_ percent: Int, height: CGFloat) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(fill(percent))
                    .frame(width: max(height, g.size.width * CGFloat(percent) / 100))
            }
        }
        .frame(height: height)
        .overlay(Capsule().strokeBorder(light ? Color.black.opacity(0.18) : Color.white.opacity(0.28), lineWidth: 4))
    }

    private func chip(_ symbol: String, _ text: String, _ color: Color) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 44, weight: .bold))
            Text(text).font(.system(size: 46, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 26).frame(height: 86)
        .background(chipFill, in: Capsule())
    }

    private var topRow: some View {
        HStack(spacing: 16) {
            if content.connection != nil || content.link != nil {
                chip(content.connectionSymbol, [content.connection, content.link].compactMap { $0 }.joined(separator: " "), ink)
            }
            Spacer(minLength: 0)
            if let measured = content.measured { chip("speedometer", measured, light ? Color(red: 0.0, green: 0.5, blue: 0.25) : Palette.ok) }
            if let healthColor { Circle().fill(healthColor).frame(width: 58, height: 58).shadow(color: healthColor, radius: 14) }
        }
        .frame(height: 86)
    }

    private var pillRow: some View {
        ViewThatFits(in: .horizontal) {
            pills(3)
            pills(2)
            pills(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pills(_ count: Int) -> some View {
        HStack(spacing: 14) {
            ForEach(Array(content.tags.prefix(count)), id: \.self) { tag in
                Text("#" + tag).lineLimit(1).foregroundStyle(pillInk)
                    .padding(.horizontal, 24).frame(height: 80)
                    .background(chipFill, in: Capsule())
            }
            if content.tags.count > count {
                Text("+\(content.tags.count - count)").foregroundStyle(dim)
            }
        }
        .font(.system(size: 44, weight: .semibold, design: .monospaced))
    }
}

/// The icon at a size in the window. Shows the largest Finder sizes' drawing.
struct FinderIconPreview: View {
    var content: FinderIconContent
    var size: CGFloat = 128
    /// Which of the three drawings to show: Finder uses a simpler one at smaller sizes.
    var detail = FinderIconArt.Detail.full
    var body: some View {
        FinderIconArt(content: content, picture: FinderIconRenderer.picture(for: content), detail: detail)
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

    private static func file(_ mount: String) -> URL {
        FinderIconStartup.isStartup(mount) ? URL(fileURLWithPath: FinderIconStartup.file)
            : URL(fileURLWithPath: mount).appendingPathComponent(FinderIconFiles.iconName)
    }

    /// The startup volume's file is rewritten in place, so a write that failed part way leaves
    /// it cut short. That is this app's own unfinished work, to be written again, and not an
    /// icon someone else put there. (Someone else's replaces the file, which then is not ours
    /// to write and is never reached here.)
    private static func ours(_ current: Data, _ mount: String) -> Bool {
        FinderIconStartup.isStartup(mount) && FinderIconStartup.damaged(current)
    }

    /// Finder and the icon cache go by the dates of the volume's root folder, which do not change
    /// when the icon file is replaced by one of the same name, so an updated icon could stay
    /// unseen until the volume was mounted again. The folder is touched and Finder asked to
    /// redraw. (The startup volume has its own way: only an administrator may touch its root.)
    private static func refresh(_ mount: String) {
        guard !FinderIconStartup.isStartup(mount) else { return }
        utimes(mount, nil)
        FinderIconStartup.askFinder("update (POSIX file \"\(mount.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" as alias)")
    }

    /// Makes `image` the volume's icon. macOS does it for every volume but the startup volume,
    /// where only an administrator may; there the icon file set up once is rewritten in place.
    private static func set(_ image: NSImage, mount: String) -> Bool {
        guard FinderIconStartup.isStartup(mount) else { return NSWorkspace.shared.setIcon(image, forFile: mount, options: []) }
        guard let data = FinderIconStartup.icns(image) else { return false }
        return FinderIconStartup.overwrite(data)
    }

    /// Puts `image` on the volume. `expecting` is the hash of the icon written last time, or nil
    /// the first time, when an icon the volume already has is copied to `backup` first.
    static func write(_ image: NSImage, mount: String, expecting: String?, backup: URL) -> Outcome {
        let current: Data?
        do { current = try read(mount) } catch { return .failed("The volume's icon could not be read, so it was left alone.") }
        var backedUp = false, copiedNow = false
        if let expecting {
            guard let current, FinderIconFiles.hash(current) == expecting || ours(current, mount) else { return .changedOutside }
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
        guard set(image, mount: mount) else {
            // Nothing on the volume changed. A copy from an earlier attempt stays: that attempt did.
            if copiedNow, (try? read(mount)) == current { try? FileManager.default.removeItem(at: backup) }
            return .failed("macOS would not write the icon to this volume.")
        }
        guard let written = try? read(mount) else {
            return .failed("The icon was set but its file could not be read back.")
        }
        refresh(mount)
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
        guard let current, FinderIconFiles.hash(current) == expecting || ours(current, mount) else { return .changedOutside }
        if FinderIconStartup.isStartup(mount) {
            // The file stays (removing it takes an administrator); the icon it held before goes
            // back into it. After the one-time setup that is always there: the standard icon,
            // or the startup volume's own.
            guard let backup, let original = try? Data(contentsOf: backup), !original.isEmpty else {
                return .failed("The icon the startup volume had before was not kept, so this one was left in place. To remove it, run in Terminal: \(FinderIconStartup.removeCommand)")
            }
            guard FinderIconStartup.overwrite(original) else { return .failed("Could not put the startup volume's icon back.") }
            try? FileManager.default.removeItem(at: backup)
            return .removed
        }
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
        refresh(mount)
        return .removed
    }
}

/// The startup volume ("Macintosh HD"). Its root is the sealed system volume, which nothing
/// writes to. macOS keeps its custom icon on the Data volume instead: `/.VolumeIcon.icns` ships
/// as a link to the file there. Creating that file and flagging the volume takes an
/// administrator, once (`setUp`); after that the file belongs to the user and Drive Manager
/// rewrites its contents like any other file. macOS only looks at the file again when the Data
/// volume's root folder changes, which also takes an administrator, so `setUp` adds a system
/// job that every half minute runs `touch` on that folder if the file is newer than it. It
/// runs nothing of Drive Manager's and takes no input. System Integrity Protection and the sealed volume are
/// not touched or changed.
enum FinderIconStartup {
    static let mount = "/"
    static let dataMount = "/System/Volumes/Data"
    static let file = dataMount + "/" + FinderIconFiles.iconName
    /// Drive Manager lists the startup disk by its Data volume, under the name Macintosh HD;
    /// either mount point means the startup volume, and the icon is the one shown for `/`.
    static func isStartup(_ mount: String) -> Bool { mount == self.mount || mount == dataMount }
    static let jobLabel = "com.joemattiello.drivemanager.startup-icon"
    static let jobFile = "/Library/LaunchDaemons/\(jobLabel).plist"

    private static func command(_ arguments: String) -> String {
        let binary = Bundle.main.executablePath ?? CommandLine.arguments[0]
        return "'" + binary.replacingOccurrences(of: "'", with: "'\\''") + "' " + arguments
    }

    static var setupCommand: String { "sudo " + command("--startup-icon-setup") }
    static var removeCommand: String { "sudo " + command("--startup-icon-remove") }
    static var setupNeeded: String {
        "The startup volume needs a one-time administrator step on its Mac before its icon can be kept up to date. In Terminal there: \(setupCommand)"
    }

    private static func regularFile() -> Bool {
        var info = stat()
        return lstat(file, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    /// The "has a custom icon" flag, which Finder keeps in the volume root's Finder info.
    private static func flagged() -> Bool {
        [dataMount, mount].contains { path in
            var info = [UInt8](repeating: 0, count: 32)
            return getxattr(path, "com.apple.FinderInfo", &info, 32, 0, 0) >= 10 && info[8] & 0x04 != 0
        }
    }

    /// True once `setUp` has run: the icon file is there, flagged, and this user may rewrite it.
    static func ready() -> Bool {
        regularFile() && flagged() && access(file, W_OK) == 0 && FileManager.default.fileExists(atPath: jobFile)
    }

    /// True for an icon file cut short by a write that failed, as opposed to someone's icon.
    static func damaged(_ data: Data) -> Bool {
        guard data.count >= 8, data.prefix(4) == Data("icns".utf8) else { return true }
        return data.dropFirst(4).prefix(4).reduce(0) { $0 << 8 | Int($1) } != data.count
    }

    @discardableResult
    private static func launchctl(_ arguments: String...) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// An icon file made from the sizes in `image`. Finder scales the two smallest from the
    /// 32 and 64 pixel drawings.
    static func icns(_ image: NSImage) -> Data? {
        func length(_ count: Int) -> Data { withUnsafeBytes(of: UInt32(count).bigEndian) { Data($0) } }
        let kinds: [(pixels: Int, names: [String])] = [(32, ["ic11"]), (64, ["ic12"]), (128, ["ic07"]), (256, ["ic08", "ic13"]),
                                                       (512, ["ic09", "ic14"]), (1024, ["ic10"])]
        let bitmaps = image.representations.compactMap { $0 as? NSBitmapImageRep }
        var body = Data()
        for kind in kinds {
            guard let bitmap = bitmaps.first(where: { $0.pixelsWide == kind.pixels }),
                  let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
            for name in kind.names { body += Data(name.utf8) + length(png.count + 8) + png }
        }
        return Data("icns".utf8) + length(body.count + 8) + body
    }

    /// Replaces the contents of the icon file, which must be there already.
    static func overwrite(_ data: Data) -> Bool {
        let descriptor = open(file, O_WRONLY | O_TRUNC | O_NOFOLLOW)
        guard descriptor >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do { try handle.write(contentsOf: data); try handle.synchronize() } catch { return false }
        // The system job makes macOS reread the file within half a minute. Finder is then asked
        // to redraw, since it does not replace an icon it is already showing by itself.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 45) { nudgeFinder() }
        return true
    }

    /// Asks Finder to redraw the startup volume. macOS asks the user once whether Drive Manager
    /// may control Finder; if they decline, Finder shows the new icon when it next starts.
    /// Not confirmed by CI, where nobody can answer that question: there Finder showed the new
    /// icon only after it was started again.
    @discardableResult
    static func nudgeFinder() -> Bool { askFinder("update startup disk") }

    /// Sends Finder one command and waits for it, at most 15 seconds.
    @discardableResult
    static func askFinder(_ command: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "with timeout of 15 seconds", "-e", "tell application \"Finder\" to " + command, "-e", "end timeout"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// The one-time step, run as root (`sudo DriveManager --startup-icon-setup`): gives the
    /// startup volume an icon file holding the icon it shows now, so nothing looks different,
    /// and hands that one file to `owner`. A custom icon it already has stays as it is.
    @MainActor
    static func setUp(owner: uid_t?) -> Bool {
        guard geteuid() == 0, let owner, owner != 0 else {
            print("Run this with sudo, from the account that uses Drive Manager."); return false
        }
        if !(regularFile() && flagged()) {
            let current = NSWorkspace.shared.icon(forFile: mount)
            guard NSWorkspace.shared.setIcon(current, forFile: mount, options: []) else {
                print("macOS would not give the startup volume an icon file."); return false
            }
        }
        guard regularFile(), lchown(file, owner, gid_t.max) == 0 else {
            print("The icon file \(file) could not be handed to user \(owner)."); return false
        }
        // The job that makes macOS look at the file again after each rewrite.
        // Every half minute: if the file is newer than the folder, touch the folder. (launchd's
        // own file watching was tried first and never fires for this file.)
        let check = "[ -n \"$(/usr/bin/find \(file) -newer \(dataMount))\" ] && /usr/bin/touch \(dataMount)"
        let job: [String: Any] = ["Label": jobLabel, "ProgramArguments": ["/bin/sh", "-c", check], "StartInterval": 30, "RunAtLoad": true]
        launchctl("bootout", "system/" + jobLabel)
        guard let data = try? PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0),
              (try? data.write(to: URL(fileURLWithPath: jobFile), options: .atomic)) != nil,
              chown(jobFile, 0, 0) == 0, chmod(jobFile, 0o644) == 0,
              launchctl("bootstrap", "system", jobFile) else {
            print("The system job \(jobFile) could not be installed."); return false
        }
        print("Done. Drive Manager can now keep the startup volume's icon up to date.")
        return true
    }

    /// Undoes `setUp` completely, as root: the icon file and the flag go.
    @MainActor
    static func removeCompletely() -> Bool {
        guard geteuid() == 0 else { print("Run this with sudo."); return false }
        launchctl("bootout", "system/" + jobLabel)
        try? FileManager.default.removeItem(atPath: jobFile)
        let cleared = NSWorkspace.shared.setIcon(nil, forFile: mount, options: [])
        if regularFile() { unlink(file) }
        print(cleared && !regularFile() ? "Done. The startup volume has its standard icon." : "The startup volume's icon could not be removed.")
        return cleared && !regularFile()
    }

    /// Asks for an administrator password and runs the one-time step. False when declined.
    static func askAdministrator() -> Bool {
        let shell = command("--startup-icon-setup \(getuid())")
        let script = "do shell script \"" + shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            + "\" with administrator privileges"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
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
                                     timeMachine: v.mount.map(FinderIconRules.timeMachine) ?? false,
                                     startupReady: v.mount.map(FinderIconStartup.isStartup) == true && FinderIconStartup.ready())
    }

    /// Lets the user pick their own picture of a drive, which replaces the bundled one.
    func chooseDrivePhoto(_ d: Device) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic]
        panel.message = "Choose a picture of \(d.model)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Artwork.setCustomPhoto(url, model: d.model, nickname: note(d).nickname)
        objectWillChange.send()
        updateFinderIcons()
    }

    func removeDrivePhoto(_ d: Device) {
        Artwork.setCustomPhoto(nil, model: d.model, nickname: note(d).nickname)
        objectWillChange.send()
        updateFinderIcons()
    }

    /// The button beside the startup volume's icon settings: asks for an administrator password.
    func setUpStartupIcon() {
        Task {
            _ = await Task.detached { FinderIconStartup.askAdministrator() }.value
            objectWillChange.send()
            updateFinderIcons()
        }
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
                        let content = store.iconContent(device, volume, settings)
                        VStack(spacing: 4) {
                            FinderIconPreview(content: content, size: 112)
                                .help("The icon at Finder's largest sizes, as in Get Info, Quick Look and large icon views.")
                            HStack(alignment: .bottom, spacing: 8) {
                                FinderIconPreview(content: content, size: 64, detail: .medium)
                                    .help("The icon as Finder draws it on the desktop and in icon views. It shows less than the large one.")
                                FinderIconPreview(content: content, size: 24, detail: .small)
                                    .help("The icon as Finder draws it in lists and the sidebar.")
                            }
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Picker("Style", selection: choice(\.style)) {
                                ForEach(FinderIconStyle.allCases) { Text($0.title).tag($0) }
                            }
                            .controlSize(.small).help(settings.style.help)
                            Picker("Colour", selection: choice(\.accent)) {
                                ForEach(FinderIconAccent.allCases) { Text($0.title).tag($0) }
                            }
                            .controlSize(.small).help("The colour of the space bar or gauge. Over 90% full it is red whatever is chosen.")
                            ForEach(VolumeIconSettings.options, id: \.title) { option in
                                Toggle(option.title, isOn: binding(option.path)).toggleStyle(.checkbox).controlSize(.small).help(option.help)
                            }
                            if volume.machine == nil, settings.hardware {
                                HStack(spacing: 6) {
                                    Button("Choose Photo…") { store.chooseDrivePhoto(device) }
                                        .help("Use your own picture of this drive, here and in the window. Without one, a bundled product photo is used when the model is known, otherwise a drawn drive.")
                                    if Artwork.customPhoto(model: device.model, nickname: store.note(device).nickname) != nil {
                                        Button("Remove Photo") { store.removeDrivePhoto(device) }
                                    }
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    if let text = store.iconBlock(volume, on: device) ?? store.iconStatusText(volume) {
                        Text(text).foregroundStyle(Palette.warn).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        if volume.machine == nil, text == FinderIconStartup.setupNeeded {
                            Button("Set Up…") { store.setUpStartupIcon() }.controlSize(.small)
                                .help("Asks for an administrator password once. It creates the startup volume's icon file on the Data volume, showing the icon it has now, lets your account update that one file, and adds a system job that tells macOS when it changed. System Integrity Protection and the sealed system volume are not changed.")
                        }
                    }
                }
            }
        }
    }

    private func choice<Value>(_ path: WritableKeyPath<VolumeIconSettings, Value>) -> Binding<Value> {
        Binding(get: { store.iconSettings(volume)[keyPath: path] },
                set: { value in
                    var settings = store.iconSettings(volume)
                    settings[keyPath: path] = value
                    store.setIconSettings(volume, settings)
                })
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
        func styled(_ index: Int, _ style: FinderIconStyle, _ accent: FinderIconAccent = .auto) -> FinderIconContent {
            var c = all[index].content
            c.style = style == .card ? nil : style
            c.accent = accent == .auto ? nil : accent
            return c
        }
        func caption(_ text: String) -> some View { Text(text).font(.system(size: 20, weight: .medium)).foregroundStyle(.black) }
        let columns = [0, 2, 3, 4, 5]
        let styles = FinderIconStyle.allCases
        // One row per style, one column per sample.
        let grid = styles.map { style in columns.map { image(styled($0, style), pixels: 512) } }
        let accents = FinderIconAccent.allCases.map { ($0.title, image(styled(0, .modular, $0), pixels: 512), image(styled(1, .activity, $0), pixels: 512)) }
        let small = [256, 128, 64, 32, 16]
        let sizes = styles.map { style in small.map { image(styled(0, style), pixels: $0) } }
        let sheet = VStack(alignment: .leading, spacing: 26) {
            HStack(spacing: 20) {
                Text("").frame(width: 120)
                ForEach(0..<columns.count, id: \.self) { c in caption(all[columns[c]].name).frame(width: 300) }
            }
            ForEach(0..<styles.count, id: \.self) { r in
                HStack(spacing: 20) {
                    caption(styles[r].title).frame(width: 120, alignment: .leading)
                    ForEach(0..<columns.count, id: \.self) { c in
                        if let picture = grid[r][c] { Image(nsImage: picture).resizable().interpolation(.high).frame(width: 300, height: 300) }
                    }
                }
            }
            caption("Colours, on Watch: Modular and Watch: Rings. Standard is green, turning orange from 75% full and red over 90%.")
            HStack(spacing: 14) {
                ForEach(0..<accents.count, id: \.self) { i in
                    VStack(spacing: 4) {
                        if let picture = accents[i].1 { Image(nsImage: picture).resizable().interpolation(.high).frame(width: 215, height: 215) }
                        if let picture = accents[i].2 { Image(nsImage: picture).resizable().interpolation(.high).frame(width: 215, height: 215) }
                        caption(accents[i].0)
                    }
                }
            }
            caption("\"\(all[0].name)\" at Finder's smaller sizes, each drawn for its size (256, 128, 64, 32 and 16 pixels)")
            HStack(alignment: .bottom, spacing: 60) {
                ForEach(0..<styles.count, id: \.self) { r in
                    HStack(alignment: .bottom, spacing: 12) {
                        ForEach(0..<small.count, id: \.self) { i in
                            if let picture = sizes[r][i] { Image(nsImage: picture).interpolation(.none).frame(width: CGFloat(small[i]), height: CGFloat(small[i])) }
                        }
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

    /// Writes the icon macOS shows for `path` to a PNG, to see what an icon change did.
    static func writeIcon(of path: String, to file: String) -> Bool {
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 256, height: 256)
        guard let data = png(icon) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: file))) != nil
    }

    /// The life of an icon on the startup volume, after `--startup-icon-setup`: written, updated
    /// and taken off again without administrator rights. Leaves `startup.icns` and, with
    /// `screenshot`, a picture of the desktop in `directory`.
    static func startupTest(directory: String, screenshot: Bool) -> Bool {
        let dir = URL(fileURLWithPath: directory), mount = FinderIconStartup.mount
        let file = URL(fileURLWithPath: FinderIconStartup.file)
        let backup = FileManager.default.temporaryDirectory.appendingPathComponent("finder-icon-test-\(UUID().uuidString).icns")
        var passed = true
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok     " : "FAILED ", what); if !ok { passed = false } }
        guard let first = FinderIconRenderer.image(all[0].content), let second = FinderIconRenderer.image(all[1].content) else {
            print("FAILED  could not draw the icons"); return false
        }
        check("the startup volume is set up", FinderIconStartup.ready())
        let original = try? Data(contentsOf: file)
        _ = writeIcon(of: mount, to: dir.appendingPathComponent("startup-0-standard.png").path)
        var hash = ""
        if case .written(let h, let backedUp) = FinderIconWriter.write(first, mount: mount, expecting: nil, backup: backup) {
            hash = h
            check("first write keeps the icon the volume had", backedUp && original != nil && (try? Data(contentsOf: backup)) == original)
        } else { check("first write, without administrator rights", false) }
        _ = writeIcon(of: mount, to: dir.appendingPathComponent("startup-1-written.png").path)
        if case .written(let h, _) = FinderIconWriter.write(second, mount: mount, expecting: hash, backup: backup) {
            check("an update replaces the icon", h != hash)
            hash = h
        } else { check("update", false) }
        check("the file on the Data volume is the one written", (try? Data(contentsOf: file)).map(FinderIconFiles.hash) == hash)
        check("an icon changed by someone else is left alone", FinderIconWriter.write(first, mount: mount, expecting: "not-the-hash", backup: backup) == .changedOutside)
        try? FileManager.default.copyItem(at: file, to: dir.appendingPathComponent("startup.icns"))
        // A write that failed part way leaves the file cut short; the next one repairs it.
        if let whole = try? Data(contentsOf: file), FinderIconStartup.overwrite(whole.prefix(1000)) {
            if case .written(let h, _) = FinderIconWriter.write(second, mount: mount, expecting: hash, backup: backup) {
                check("a file cut short by a failed write is written again, and the earlier icon is still kept",
                      h == hash && (try? Data(contentsOf: backup)) == original)
            } else { check("write after a failed one", false) }
        } else { check("cutting the file short", false) }
        _ = writeIcon(of: mount, to: dir.appendingPathComponent("startup-2-updated.png").path)
        if screenshot {
            // What a user would see: first after the system job has had time, then after
            // Finder was asked to redraw, then in a Finder started afresh.
            func run(_ tool: String, _ arguments: String...) {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: tool)
                process.arguments = arguments
                try? process.run()
                process.waitUntilExit()
            }
            func capture(_ name: String) { run("/usr/sbin/screencapture", "-x", dir.appendingPathComponent(name).path) }
            run("/bin/sleep", "45")
            capture("startup-desktop-1-waited.png")
            print(FinderIconStartup.nudgeFinder() ? "Finder was asked to redraw" : "Finder could not be asked to redraw")
            run("/bin/sleep", "8")
            capture("startup-desktop-2-told.png")
            run("/usr/bin/killall", "Finder")
            run("/bin/sleep", "10")
            capture("startup-desktop-3-relaunched.png")
        }
        check("turning it off succeeds", FinderIconWriter.remove(mount: mount, expecting: hash, backup: backup) == .removed)
        check("the icon the volume had is back, byte for byte", original != nil && (try? Data(contentsOf: file)) == original)
        _ = writeIcon(of: mount, to: dir.appendingPathComponent("startup-3-restored.png").path)
        return passed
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
