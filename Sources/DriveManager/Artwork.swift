import SwiftUI
import AppKit

/// Pictures of the physical devices. Your own photo wins: drop `<nickname>.png` (or .jpg / .heic)
/// into ~/Library/Application Support/DriveManager/photos/. Otherwise a bundled product shot is used.
enum Artwork {
    private static let stock: [(match: String, file: String)] = [
        ("Portable SSD X5", "samsung-x5.png"), ("Expansion", "seagate-expansion.png"),
        ("Drobo", "drobo-8d.png"), ("Extreme", "sandisk-extreme.jpg"), ("B75", "sp-b75-pro.jpg"), ("SABRENT DISK", "sabrent-4bay.jpg"),
    ]
    static let photosDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DriveManager/photos")
    private static var cache: [String: NSImage?] = [:]

    private static let kinds = ["png", "jpg", "jpeg", "heic"]

    /// File names a drive's own photo may have: its nickname, then its model.
    private static func names(model: String, nickname: String) -> [String] {
        [nickname, model].map { $0.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") }.filter { !$0.isEmpty }
    }

    /// The user's own picture of a drive, in `photosDir`.
    static func customPhoto(model: String, nickname: String) -> URL? {
        for name in names(model: model, nickname: nickname) {
            for kind in kinds {
                let url = photosDir.appendingPathComponent("\(name).\(kind)")
                if FileManager.default.fileExists(atPath: url.path) { return url }
            }
        }
        return nil
    }

    /// Copies `source` in as the drive's own picture, or removes the one it has. The new picture
    /// is read and checked first, so a file that cannot be used, or that is the picture already
    /// in place, never costs the drive the picture it has.
    @discardableResult
    static func setCustomPhoto(_ source: URL?, model: String, nickname: String) -> Bool {
        let fm = FileManager.default
        let all = names(model: model, nickname: nickname)
        var incoming: (data: Data, kind: String)?
        if let source {
            let kind = source.pathExtension.lowercased()
            guard all.first != nil, kinds.contains(kind), let data = try? Data(contentsOf: source), NSImage(data: data) != nil else { return false }
            incoming = (data, kind)
        }
        try? fm.createDirectory(at: photosDir, withIntermediateDirectories: true)
        for name in all {
            for kind in kinds { try? fm.removeItem(at: photosDir.appendingPathComponent("\(name).\(kind)")) }
        }
        var saved = true
        if let incoming, let name = all.first {
            saved = (try? incoming.data.write(to: photosDir.appendingPathComponent("\(name).\(incoming.kind)"), options: .atomic)) != nil
        }
        forgetCache()
        return saved
    }

    /// Changes when the drive's own picture does, so what is drawn from it can be redrawn.
    static func stamp(model: String, nickname: String) -> String? {
        guard let url = customPhoto(model: model, nickname: nickname) else { return nil }
        let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return url.lastPathComponent + "@" + String(Int(changed?.timeIntervalSince1970 ?? 0))
    }

    static func image(model: String, nickname: String) -> NSImage? {
        let key = model + "|" + nickname
        if let hit = cache[key] { return hit }
        var found = customPhoto(model: model, nickname: nickname).flatMap { NSImage(contentsOf: $0) }
        if found == nil, model.localizedCaseInsensitiveContains("APPLE SSD") {
            // The Mac's own built-in drive: the picture macOS has of this Mac, whichever it is.
            found = NSImage(named: NSImage.computerName)
        }
        if found == nil, let file = stock.first(where: { model.localizedCaseInsensitiveContains($0.match) })?.file,
           let dir = Bundle.main.resourceURL?.appendingPathComponent("Artwork") {
            found = NSImage(contentsOf: dir.appendingPathComponent(file))
        }
        cache[key] = found
        return found
    }

    static func forgetCache() { cache = [:] }
}

struct DevicePhoto: View {
    @EnvironmentObject var store: Store
    var device: Device
    var size: CGFloat = 52
    var body: some View {
        Group {
            if let img = Artwork.image(model: device.model, nickname: store.note(device).nickname) {
                Image(nsImage: img).resizable().interpolation(.high).scaledToFit().padding(size * 0.06)
            } else {
                GenericIconView(icon: GenericIcon.of(device)).padding(size * 0.1)
            }
        }
        .frame(width: size, height: size)
        .background(Color.white, in: RoundedRectangle(cornerRadius: size * 0.14))
        .opacity(device.connected ? 1 : 0.5)
    }
}
