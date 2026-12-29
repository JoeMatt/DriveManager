import AppKit
import SwiftUI
import IOKit

/// Drawn icons for hardware that has no product photo.
enum GenericIcon: String, Codable { case hdd, nvme, sataSSD, stick, ilok, elicenser

    static func of(_ d: Device) -> GenericIcon {
        let m = d.model.lowercased()
        if m.contains("jetdrive") || d.vendor.lowercased().contains("jetdrive") { return .sataSSD }   // laptop SSD in a Transcend case
        if ["flash", "cruzer", "datatraveler"].contains(where: m.contains) { return .stick }
        let inside = (d.smart ?? []).map { $0.model.uppercased() }
        if !inside.isEmpty && inside.allSatisfy({ $0.hasPrefix("ST") || $0.hasPrefix("WD") || $0.hasPrefix("HGST") || $0.hasPrefix("TOSHIBA") }) { return .hdd }
        if !inside.isEmpty && d.bays.isEmpty && !d.id.hasPrefix("scsi:") { return .sataSSD }
        if d.id.hasPrefix("nvme:") || m.contains("rtl9210") || m.contains("nvme") { return .nvme }
        if d.media == "HDD" || !d.bays.isEmpty || (d.media != "SSD" && d.size >= 4_000_000_000_000) { return .hdd }
        if d.media != "SSD" && d.size > 0 && d.size <= 300_000_000_000 { return .stick }
        return .sataSSD
    }
}

struct GenericIconView: View {
    var icon: GenericIcon
    private let ink = Color(white: 0.22), metal = Color(white: 0.72), light = Color(white: 0.9)

    var body: some View {
        Canvas { g, size in
            let s = min(size.width, size.height) / 100
            g.translateBy(x: (size.width - 100 * s) / 2, y: (size.height - 100 * s) / 2)
            g.scaleBy(x: s, y: s)
            func rr(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> Path { Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r) }
            func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
            func label(_ t: String, _ x: CGFloat, _ y: CGFloat, _ pt: CGFloat, _ c: Color) {
                g.draw(Text(t).font(.system(size: pt, weight: .heavy, design: .rounded)).foregroundColor(c), at: CGPoint(x: x, y: y))
            }
            switch icon {
            case .hdd:                                   // 3.5" drive, lid off: platter and arm
                g.fill(rr(18, 8, 64, 84, 6), with: .color(ink))
                g.fill(dot(48, 44, 27), with: .color(metal))
                g.stroke(dot(48, 44, 18), with: .color(light), lineWidth: 1)
                g.fill(dot(48, 44, 7), with: .color(ink))
                var arm = Path(); arm.move(to: CGPoint(x: 70, y: 80)); arm.addLine(to: CGPoint(x: 52, y: 52))
                g.stroke(arm, with: .color(light), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                g.fill(dot(70, 80, 6), with: .color(metal))
            case .nvme:                                  // M.2 2280 stick
                g.fill(rr(34, 6, 32, 88, 3), with: .color(Color(red: 0.1, green: 0.35, blue: 0.25)))
                g.fill(rr(39, 14, 22, 20, 2), with: .color(ink))
                g.fill(rr(39, 38, 22, 20, 2), with: .color(ink))
                g.fill(rr(42, 62, 16, 12, 2), with: .color(ink))
                for i in 0..<7 { g.fill(rr(36 + CGFloat(i) * 4, 86, 2.4, 8, 0), with: .color(Color(red: 0.85, green: 0.68, blue: 0.2))) }
                g.fill(rr(54, 88, 4, 6, 0), with: .color(.white))
                g.stroke(dot(50, 9, 3), with: .color(metal), lineWidth: 1.5)
            case .sataSSD:                               // 2.5" SATA SSD
                g.fill(rr(16, 10, 68, 80, 7), with: .color(ink))
                g.fill(rr(24, 20, 52, 34, 3), with: .color(light))
                label("SSD", 50, 37, 17, ink)
                for (x, y) in [(22.0, 16.0), (78, 16), (22, 84), (78, 84)] { g.fill(dot(x, y, 2), with: .color(metal)) }
                g.fill(rr(30, 86, 40, 4, 0), with: .color(Color(red: 0.85, green: 0.68, blue: 0.2)))
            case .stick:                                 // USB thumb drive
                g.fill(rr(36, 4, 28, 26, 2), with: .color(metal))
                g.fill(rr(41, 11, 6, 6, 0), with: .color(ink)); g.fill(rr(53, 11, 6, 6, 0), with: .color(ink))
                g.fill(rr(30, 28, 40, 66, 8), with: .color(ink))
                g.fill(dot(50, 82, 4), with: .color(light))
            case .ilok:                                  // iLok licence key
                g.fill(rr(38, 4, 24, 22, 2), with: .color(metal))
                g.fill(rr(30, 24, 40, 70, 12), with: .color(Color(red: 0.1, green: 0.45, blue: 0.85)))
                g.fill(dot(50, 82, 6), with: .color(.white))
                label("iLok", 50, 50, 13, .white)
            case .elicenser:                             // Steinberg USB-eLicenser
                g.fill(rr(38, 4, 24, 22, 2), with: .color(metal))
                g.fill(rr(32, 24, 36, 70, 5), with: .color(Color(red: 0.72, green: 0.1, blue: 0.12)))
                g.fill(dot(50, 84, 3), with: .color(Color(red: 1, green: 0.3, blue: 0.3)))
                label("eL", 50, 52, 17, .white)
            }
        }
    }
}

/// A maker of USB licence keys and the app that manages its keys.
struct DongleKind {
    var vendor: Int            // USB vendor id
    var prefix: String
    var name: String
    var icon: GenericIcon
    var appName: String
    var bundleIDs: [String]
    var appNames: [String]     // names to look for in the Applications folders when no bundle id matches

    // Bundle ids and file names differ between versions of these apps, so each maker lists every
    // one it has shipped under. Steinberg's app still carries the id of the Syncrosoft product it
    // grew out of, and installs as "License Control Center" or "eLicenser Control Center".
    static let all = [
        DongleKind(vendor: 0x088E, prefix: "ilok", name: "iLok", icon: .ilok, appName: "iLok License Manager",
                   bundleIDs: ["com.paceap.eden.iLokLicenseManager", "com.paceap.iLokLicenseManager"],
                   appNames: ["iLok License Manager"]),
        DongleKind(vendor: 0x0819, prefix: "elicenser", name: "Steinberg eLicenser", icon: .elicenser, appName: "eLicenser Control Center",
                   bundleIDs: ["com.Syncrosoft.LCC", "com.eLicenser.eLicenserControl", "com.steinberg.eLicenserControl"],
                   appNames: ["eLicenser Control Center", "License Control Center"]),
        DongleKind(vendor: 0x064F, prefix: "codemeter", name: "CodeMeter", icon: .ilok, appName: "CodeMeter Control Center",
                   bundleIDs: ["com.wibu.CodeMeterMacX", "com.wibu.CodeMeter"], appNames: ["CodeMeter", "CodeMeter Control Center"]),
    ]

    static let appFolders = ["/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications"]

    /// Where the maker's app is installed, or nil.
    var app: URL? {
        app(byBundleID: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
            folders: Self.appFolders, exists: { FileManager.default.fileExists(atPath: $0) })
    }

    /// The lookup behind `app`, with the system parts passed in so tests can stand in for them.
    func app(byBundleID: (String) -> URL?, folders: [String], exists: (String) -> Bool) -> URL? {
        for id in bundleIDs { if let u = byBundleID(id) { return u } }
        for folder in folders {
            for n in appNames {
                let u = URL(fileURLWithPath: folder).appendingPathComponent(n + ".app")
                if exists(u.path) { return u }
            }
        }
        return nil
    }
}

/// USB licence keys. Shown so nobody unplugs them by accident. The app never does anything to a
/// key; it can open the maker's own app when one is plugged in.
struct Dongle: Identifiable, Hashable {
    var id: String
    var name: String
    var icon: GenericIcon
    var kind: DongleKind? { DongleKind.all.first { id.hasPrefix($0.prefix + ":") } }

    /// Opens the maker's app. Returns false when it is not installed.
    @discardableResult func openApp() -> Bool {
        guard let url = kind?.app else { return false }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    static func scan() -> [Dongle] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [Dongle] = []
        while case let e = IOIteratorNext(it), e != 0 {
            defer { IOObjectRelease(e) }
            func prop(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(e, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
            let vendor = (prop("idVendor") as? Int) ?? 0
            let loc = (prop("locationID") as? Int) ?? out.count
            if let kind = DongleKind.all.first(where: { $0.vendor == vendor }) {
                out.append(Dongle(id: "\(kind.prefix):\(loc)", name: kind.name, icon: kind.icon))
            }
        }
        return out
    }
}

struct DongleStrip: View {
    var dongles: [Dongle]
    var body: some View {
        HStack(spacing: 14) {
            Text("LICENCE KEYS — LEAVE PLUGGED IN").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(Palette.dim)
            ForEach(dongles) { d in
                HStack(spacing: 6) {
                    GenericIconView(icon: d.icon).frame(width: 26, height: 26).background(Color.white, in: RoundedRectangle(cornerRadius: 5))
                    Text(d.name).font(.system(size: 12, weight: .semibold, design: .monospaced))
                    if let app = d.kind?.app {
                        Button("Open") { d.openApp() }.controlSize(.small).help("Open \(app.deletingPathExtension().lastPathComponent)")
                    }
                }
            }
            Spacer()
        }.padding(.horizontal, 16).padding(.vertical, 7).background(Palette.bg.opacity(0.9)).overlay(alignment: .top) { Divider() }
    }
}
