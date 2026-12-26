import Foundation
import IOKit

/// Reads the IOKit registry: every physical disk and the chain of parents above it.
struct RawAncestor {
    let cls: String
    let name: String
    let props: [String: Any]
}

struct RawDisk {
    let bsd: String
    let mediaName: String
    let size: Int64
    let ancestors: [RawAncestor]   // nearest parent first
}

/// The `bus` of a mounted disk image, which is shown only when asked for and never remembered.
let diskImageBus = "Disk Image"

enum HardwareScanner {
    private static let diskImageAncestors: Set<String> = [
        "AppleDiskImageDevice", "AppleDiskImagesController", "IOHDIXController",
        "IODiskImageBlockStorageDeviceInKernel"
    ]

    private static func cls(_ e: io_registry_entry_t) -> String {
        var b = [CChar](repeating: 0, count: 128); IOObjectGetClass(e, &b); return String(cString: b)
    }
    private static func name(_ e: io_registry_entry_t) -> String {
        var b = [CChar](repeating: 0, count: 128); IORegistryEntryGetName(e, &b); return String(cString: b)
    }
    private static func props(_ e: io_registry_entry_t) -> [String: Any] {
        var u: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(e, &u, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return [:] }
        return (u?.takeRetainedValue() as? [String: Any]) ?? [:]
    }

    static func rawDisks() -> [RawDisk] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMedia"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [RawDisk] = []
        while case let m = IOIteratorNext(it), m != 0 {
            defer { IOObjectRelease(m) }
            guard cls(m) == "IOMedia" else { continue }
            let p = props(m)
            guard p["Whole"] as? Bool == true, let bsd = p["BSD Name"] as? String else { continue }
            var anc: [RawAncestor] = []
            var cur = m
            IOObjectRetain(cur)
            for _ in 0..<48 {
                var parent: io_registry_entry_t = 0
                let ok = IORegistryEntryGetParentEntry(cur, kIOServicePlane, &parent) == KERN_SUCCESS
                IOObjectRelease(cur)
                guard ok, parent != 0 else { cur = 0; break }
                let c = cls(parent)
                var p = props(parent)
                // Two things the registry does not hold as plain properties (see LinkSpeed.swift).
                if c == "IOUSBHostDevice", let bos = UsbCapability.read(parent, props: p) { p[UsbCapability.bosKey] = bos }
                if let path = p["UsbIOPort"] as? String, let cable = UsbCapability.cableBps(path: path) { p[UsbCapability.cableKey] = cable }
                anc.append(RawAncestor(cls: c, name: name(parent), props: p))
                cur = parent
            }
            if cur != 0 { IOObjectRelease(cur) }
            out.append(RawDisk(bsd: bsd, mediaName: name(m).replacingOccurrences(of: " Media", with: ""),
                               size: (p["Size"] as? NSNumber)?.int64Value ?? 0, ancestors: anc))
        }
        return out
    }

    private static func firstByte(_ v: Any?) -> Int? {
        if let d = v as? Data, let b = d.first { return Int(b) }
        return (v as? NSNumber)?.intValue
    }

    /// Turns the raw chains into devices (grouped by physical box) with a cable path each.
    /// Mounted disk images are left out unless `includeImages` is set.
    static func devices(from disks: [RawDisk] = rawDisks(), includeImages: Bool = false, thunderbolt: [Int: [Thunderbolt.Node]] = Thunderbolt.scan()) -> [Device] {
        var byKey: [String: Device] = [:]
        var order: [String] = []
        for d in disks {
            let proto = d.ancestors.lazy.compactMap { $0.props["Protocol Characteristics"] as? [String: Any] }.first ?? [:]
            let chars = d.ancestors.lazy.compactMap { $0.props["Device Characteristics"] as? [String: Any] }.first ?? [:]
            let inter = proto["Physical Interconnect"] as? String ?? "?"
            // Disk image stacks can omit Physical Interconnect.
            if inter == "Virtual Interface" || d.ancestors.contains(where: { diskImageAncestors.contains($0.cls) }) {
                guard includeImages else { continue }
                // One entry per attached image: nothing is remembered about them, so the BSD name will do.
                let key = "image:\(d.bsd)"
                if byKey[key] == nil {
                    order.append(key)
                    byKey[key] = Device(id: key, model: d.mediaName.isEmpty ? "Disk Image" : d.mediaName, vendor: "", serial: nil, media: "?", bus: diskImageBus,
                                        linkBps: nil, size: d.size, disks: [d.bsd], volumes: [], route: [Hop(id: "port:images", name: "Disk images", linkBps: nil)])
                }
                continue
            }
            let location = proto["Physical Interconnect Location"] as? String ?? ""

            let usb = d.ancestors.filter { $0.cls == "IOUSBHostDevice" }
            let nvmeSerial = d.ancestors.first { $0.cls.contains("NVMeController") || $0.cls.contains("ANS") }?.props["Serial Number"] as? String
            let userSCSI = d.ancestors.first { $0.cls == "IOUserSCSIParallelInterfaceController" }

            var key: String, vendor = (chars["Vendor Name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            var model = (chars["Product Name"] as? String ?? d.mediaName).trimmingCharacters(in: .whitespaces)
            var serial: String?
            var link: Double?
            var maxLink: Double?
            var bus = inter
            if let u = usb.first {
                serial = u.props["USB Serial Number"] as? String
                vendor = (u.props["USB Vendor Name"] as? String) ?? vendor
                link = (u.props["UsbLinkSpeed"] as? NSNumber)?.doubleValue
                maxLink = (u.props[UsbCapability.bosKey] as? Data).flatMap(UsbCapability.maxBps(bos:))
                let loc = (u.props["locationID"] as? NSNumber)?.intValue ?? 0
                key = (serial.map { !$0.isEmpty && $0 != "Not Provided" } ?? false) ? "usb:\(vendor):\(serial!)" : "usb:\(vendor):\(model):loc\(loc)"
                bus = "USB"
                if model.isEmpty || model.hasPrefix("DISK") { model = d.mediaName }
            } else if let s = userSCSI {
                key = "scsi:\(s.name)"; bus = "Thunderbolt"
                model = d.mediaName
            } else if let s = nvmeSerial {
                key = "nvme:\(s)"; serial = s
                bus = location == "Internal" ? "Internal" : "Thunderbolt"
            } else {
                key = "disk:\(model):\(d.size)"
            }

            // Cable path, root first.
            var route: [Hop] = []
            if let tb = d.ancestors.first(where: { $0.name.hasPrefix("apciec") }) {
                let n = firstByte(tb.props["port-number"]) ?? ((Int(tb.name.dropFirst(6)) ?? 0) + 1)
                route.append(Hop(id: "port:tb\(n)", name: "Thunderbolt port \(n)", linkBps: nil))
                if bus == "USB" || bus == "SCSI" { /* tunnelled through Thunderbolt */ }
            } else if let drd = d.ancestors.first(where: { $0.cls == "AppleARMIODevice" && $0.name.hasPrefix("usb-drd") }) {
                let n = firstByte(drd.props["port-number"]) ?? ((Int(drd.name.dropFirst(7)) ?? 0) + 1)
                route.append(Hop(id: "port:tb\(n)", name: "Thunderbolt port \(n)", linkBps: nil))
            } else if d.ancestors.contains(where: { $0.name == "pcie-xhci" }) {
                route.append(Hop(id: "port:usba", name: "USB-A ports", linkBps: nil))
            } else if location == "Internal" {
                route.append(Hop(id: "port:internal", name: "Internal", linkBps: nil))
            } else {
                route.append(Hop(id: "port:other", name: "Other", linkBps: nil))
            }
            if bus == "USB" { route[0].cableBps = d.ancestors.lazy.compactMap { $0.props[UsbCapability.cableKey] as? Double }.first }
            for sw in d.ancestors.reversed() where sw.cls.contains("IOThunderboltSwitch") {
                guard let depth = (sw.props["Depth"] as? NSNumber)?.intValue, depth > 0 else { continue }
                let n = [sw.props["Device Vendor Name"] as? String, sw.props["Device Model Name"] as? String].compactMap { $0 }.joined(separator: " ")
                route.append(Hop(id: "tbsw:\(sw.props["UID"] ?? n)", name: n.isEmpty ? "Thunderbolt device" : n, linkBps: nil))
            }
            for hub in usb.dropFirst().reversed() {
                let loc = (hub.props["locationID"] as? NSNumber)?.intValue ?? 0
                let v = hub.props["USB Vendor Name"] as? String ?? ""
                let n = hub.props["USB Product Name"] as? String ?? hub.name
                let builtIn = v == "Apple" || v == "Apple Inc."
                let viaTB = route.first?.id.hasPrefix("port:tb") == true && route.count == 1
                route.append(Hop(id: "hub:\(loc)", name: builtIn ? "Built-in USB hub" : viaTB ? "Thunderbolt hub (USB side)" : "\(v) \(n)".trimmingCharacters(in: .whitespaces),
                                 linkBps: (hub.props["UsbLinkSpeed"] as? NSNumber)?.doubleValue,
                                 maxBps: (hub.props[UsbCapability.bosKey] as? Data).flatMap(UsbCapability.maxBps(bos:))))
            }

            var tbLinks: [TBLink]?
            if let first = route.first, first.id.hasPrefix("port:tb"), let nodes = thunderbolt[Int(first.id.dropFirst(7)) ?? 0] {
                let path = Thunderbolt.path(in: nodes, matching: "\(vendor) \(model) \(d.mediaName) \(key)")
                if !path.isEmpty { tbLinks = path }
            }

            let medium = chars["Medium Type"] as? String ?? d.ancestors.lazy.compactMap { $0.props["Medium Type"] as? String }.first
            let media = medium == "Solid State" ? "SSD" : (medium == "Rotational" || model.uppercased().contains("HDD")) ? "HDD" : "?"

            if var e = byKey[key] {
                e.disks.append(d.bsd); e.size += d.size
                byKey[key] = e
            } else {
                order.append(key)
                byKey[key] = Device(id: key, model: model, vendor: vendor, serial: serial, media: media, bus: bus, linkBps: link, maxLinkBps: maxLink, tbLinks: tbLinks,
                                    size: d.size, disks: [d.bsd], volumes: [], route: route)
            }
        }
        return order.compactMap { byKey[$0] }
    }
}
