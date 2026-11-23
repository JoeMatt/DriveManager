import SwiftUI
import AppKit

/// Pictures of the physical devices. Your own photo wins: drop `<nickname>.png` (or .jpg / .heic)
/// into ~/Library/Application Support/DriveManager/photos/. Otherwise a bundled product shot is used.
enum Artwork {
    private static let stock: [(match: String, file: String)] = [
        ("APPLE SSD", "mac-studio.png"), ("Portable SSD X5", "samsung-x5.png"), ("Expansion", "seagate-expansion.png"),
        ("Drobo", "drobo-8d.png"), ("Extreme", "sandisk-extreme.jpg"), ("B75", "sp-b75-pro.jpg"), ("SABRENT DISK", "sabrent-4bay.jpg"),
    ]
    static let photosDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DriveManager/photos")
    private static var cache: [String: NSImage?] = [:]

    static func image(model: String, nickname: String) -> NSImage? {
        let key = model + "|" + nickname
        if let hit = cache[key] { return hit }
        var found: NSImage?
        if !nickname.isEmpty {
            for ext in ["png", "jpg", "jpeg", "heic"] where found == nil {
                found = NSImage(contentsOf: photosDir.appendingPathComponent("\(nickname).\(ext)"))
            }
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
