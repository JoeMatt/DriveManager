import AppKit
import SwiftUI

/// Who made a bare drive, worked out from its model string.
struct DriveMaker: Hashable {
    var name: String
    var color: Color

    private static let seagate = DriveMaker(name: "Seagate", color: Color(red: 0.42, green: 0.75, blue: 0.27))
    private static let wd = DriveMaker(name: "WD", color: Color(red: 0.0, green: 0.55, blue: 0.87))
    private static let hgst = DriveMaker(name: "HGST", color: Color(red: 0.85, green: 0.12, blue: 0.15))
    private static let toshiba = DriveMaker(name: "Toshiba", color: Color(red: 0.90, green: 0.0, blue: 0.07))
    private static let samsung = DriveMaker(name: "Samsung", color: Color(red: 0.08, green: 0.16, blue: 0.63))
    private static let crucial = DriveMaker(name: "Crucial", color: Color(red: 0.0, green: 0.36, blue: 0.73))
    private static let micron = DriveMaker(name: "Micron", color: Color(red: 0.0, green: 0.45, blue: 0.81))
    private static let sandisk = DriveMaker(name: "SanDisk", color: Color(red: 0.93, green: 0.11, blue: 0.14))
    private static let kingston = DriveMaker(name: "Kingston", color: Color(red: 0.78, green: 0.06, blue: 0.18))
    private static let intel = DriveMaker(name: "Intel", color: Color(red: 0.0, green: 0.44, blue: 0.77))
    private static let hynix = DriveMaker(name: "SK hynix", color: Color(red: 0.93, green: 0.42, blue: 0.0))
    private static let maxtor = DriveMaker(name: "Maxtor", color: Color(red: 0.75, green: 0.1, blue: 0.1))
    private static let fujitsu = DriveMaker(name: "Fujitsu", color: Color(red: 0.85, green: 0.0, blue: 0.0))
    private static let apple = DriveMaker(name: "Apple", color: Color(white: 0.35))
    private static let sabrent = DriveMaker(name: "Sabrent", color: Color(red: 0.0, green: 0.4, blue: 0.7))
    private static let adata = DriveMaker(name: "ADATA", color: Color(red: 0.0, green: 0.3, blue: 0.62))
    private static let pny = DriveMaker(name: "PNY", color: Color(red: 0.8, green: 0.1, blue: 0.1))
    private static let teamgroup = DriveMaker(name: "TEAMGROUP", color: Color(red: 0.75, green: 0.1, blue: 0.12))
    private static let sp = DriveMaker(name: "Silicon Power", color: Color(red: 0.0, green: 0.35, blue: 0.65))

    /// A maker's name anywhere in the model wins; otherwise the model number's prefix decides.
    private static let words: [(String, DriveMaker)] = [
        ("SEAGATE", seagate), ("WESTERN DIGITAL", wd), ("WDC", wd), ("HGST", hgst), ("HITACHI", hgst), ("TOSHIBA", toshiba), ("KIOXIA", toshiba),
        ("SAMSUNG", samsung), ("CRUCIAL", crucial), ("MICRON", micron), ("SANDISK", sandisk), ("KINGSTON", kingston), ("INTEL", intel),
        ("HYNIX", hynix), ("MAXTOR", maxtor), ("FUJITSU", fujitsu), ("APPLE", apple), ("SABRENT", sabrent), ("ADATA", adata), ("PNY", pny),
        ("TEAM", teamgroup), ("SPCC", sp), ("SILICON POWER", sp),
    ]
    private static let prefixes: [(String, DriveMaker)] = [
        ("WD", wd), ("ST", seagate), ("HUH", hgst), ("HUS", hgst), ("HDN", hgst), ("HDS", hgst), ("HTS", hgst), ("HDT", hgst),
        ("MG0", toshiba), ("MD0", toshiba), ("MN0", toshiba), ("DT0", toshiba), ("MQ0", toshiba), ("HDW", toshiba), ("THN", toshiba),
        ("MZ", samsung), ("HD1", samsung), ("HD2", samsung), ("CT", crucial), ("MTFD", micron), ("SDSS", sandisk),
        ("SA400", kingston), ("SKC", kingston), ("SV300", kingston), ("SSDSC", intel), ("SSDPE", intel), ("HFS", hynix), ("SHG", hynix),
        ("MHZ", fujitsu), ("MJA", fujitsu), ("6Y", maxtor), ("7Y", maxtor),
    ]

    static func of(model: String) -> DriveMaker? {
        let m = model.uppercased().trimmingCharacters(in: .whitespaces)
        guard !m.isEmpty else { return nil }
        if let hit = words.first(where: { m.contains($0.0) }) { return hit.1 }
        // "ST" alone would also match words like STORAGE: a Seagate model number goes on with a digit.
        if m.hasPrefix("ST"), !(m.dropFirst(2).first?.isNumber ?? false) { return prefixes.dropFirst(2).first { m.hasPrefix($0.0) }?.1 }
        return prefixes.first { m.hasPrefix($0.0) }?.1
    }
}

/// The maker as a small coloured wordmark. To show a real logo instead, drop `<Maker name>.png`
/// into ~/Library/Application Support/DriveManager/logos/ (for example `Seagate.png`).
struct MakerBadge: View {
    var model: String
    var height: CGFloat = 14
    private static let logosDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DriveManager/logos")
    private static var cache: [String: NSImage?] = [:]

    private static func logo(_ name: String) -> NSImage? {
        if let hit = cache[name] { return hit }
        let image = NSImage(contentsOf: logosDir.appendingPathComponent(name + ".png"))
        cache[name] = image
        return image
    }

    var body: some View {
        if let maker = DriveMaker.of(model: model) {
            if let logo = Self.logo(maker.name) {
                Image(nsImage: logo).resizable().interpolation(.high).scaledToFit().frame(height: height)
                    .padding(2).background(Color.white, in: RoundedRectangle(cornerRadius: 3)).help(maker.name)
            } else {
                Text(maker.name.uppercased()).font(.system(size: height * 0.62, weight: .black, design: .rounded)).kerning(0.4)
                    .foregroundStyle(.white).padding(.horizontal, 5).frame(height: height)
                    .background(maker.color, in: RoundedRectangle(cornerRadius: 3)).fixedSize().help("Made by \(maker.name)")
            }
        }
    }
}
