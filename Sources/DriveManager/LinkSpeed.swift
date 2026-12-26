import Foundation
import IOKit
import IOKit.usb
import IOKit.usb.IOUSBLib

/// What a USB device and a Mac port say they can do, beyond the speed they are linked at now.
///
/// The registry holds the negotiated speed (`UsbLinkSpeed`) but not the fastest one a device
/// supports. That is in the device's BOS descriptor, read here with one standard GET_DESCRIPTOR
/// request. It needs no entitlement and does not open the device, so the mass storage driver keeps
/// it. A device reports its USB interface (the enclosure's bridge chip), never the disk inside.
enum UsbCapability {
    /// Keys added to a `RawAncestor`'s properties by the scan.
    static let bosKey = "DriveManager BOS"
    static let cableKey = "DriveManager Cable"

    /// The fastest speed a BOS descriptor names, in bits per second. Nil when it names none.
    /// A SuperSpeedPlus entry gives the speed of one lane, so a 20 Gb/s (Gen 2x2) device reads
    /// as 10 Gb/s here. Macs link those at 10 Gb/s, so nothing is lost by that.
    static func maxBps(bos data: Data) -> Double? {
        let b = [UInt8](data)
        guard b.count >= 5, b[1] == 0x0F else { return nil }
        var best: Double?
        var i = Int(b[0])
        while i + 3 <= b.count {
            let len = Int(b[i])
            guard len >= 3, i + len <= b.count, b[i + 1] == 0x10 else { break }
            switch b[i + 2] {
            case 0x03 where len >= 6:   // SuperSpeed USB: wSpeedsSupported, bit 3 is 5 Gb/s
                let speeds = Int(b[i + 4]) | Int(b[i + 5]) << 8
                if speeds & 0x8 != 0 { best = max(best ?? 0, 5e9) }
            case 0x0A where len >= 12:  // SuperSpeedPlus: a list of sublink speeds
                let count = Int(b[i + 4] & 0x1F) + 1
                for n in 0..<count where i + 12 + n * 4 + 4 <= i + len {
                    let o = i + 12 + n * 4
                    let exponent = Int(b[o] >> 4) & 0x3
                    let mantissa = Double(Int(b[o + 2]) | Int(b[o + 3]) << 8)
                    best = max(best ?? 0, mantissa * [1, 1e3, 1e6, 1e9][exponent])
                }
            default: break
            }
            i += len
        }
        return best
    }

    private static let lock = NSLock()
    private static var cache: [String: Data] = [:]   // empty data: asked, and it has none

    /// The BOS descriptor of a USB device, asked for once each time the device is plugged in.
    static func read(_ service: io_registry_entry_t, props: [String: Any]) -> Data? {
        // Devices older than USB 2.1 have no BOS descriptor, and some take seconds to say so.
        guard let bcd = (props["bcdUSB"] as? NSNumber)?.intValue, bcd >= 0x0210 else { return nil }
        let key = "\(props["sessionID"] ?? "")/\(props["locationID"] ?? "")"
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[key] { return hit.isEmpty ? nil : hit }
        let data = request(service)
        cache[key] = data ?? Data()
        return data
    }

    private static func uuid(_ s: String) -> CFUUID { CFUUIDCreateFromString(nil, s as CFString) }

    private static func request(_ service: io_registry_entry_t) -> Data? {
        // kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID and kIOUSBDeviceInterfaceID: C macros Swift can't see.
        var plug: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        guard IOCreatePlugInInterfaceForService(service, uuid("9DC7B780-9EC0-11D4-A54F-000A27052861"),
                                                uuid("C244E858-109C-11D4-91D4-0050E4C6426F"), &plug, &score) == KERN_SUCCESS,
              let plug, let plugTable = plug.pointee?.pointee else { return nil }
        defer { _ = plugTable.Release(plug) }
        var raw: LPVOID?
        guard plugTable.QueryInterface(plug, CFUUIDGetUUIDBytes(uuid("5C8187D0-9EF3-11D4-8B45-000A27052861")), &raw) == 0, let raw else { return nil }
        let dev = raw.assumingMemoryBound(to: UnsafeMutablePointer<IOUSBDeviceInterface>?.self)
        guard let table = dev.pointee?.pointee else { return nil }
        defer { _ = table.Release(dev) }

        func descriptor(_ length: Int) -> [UInt8]? {
            var buf = [UInt8](repeating: 0, count: length)
            var done = 0
            let r: IOReturn = buf.withUnsafeMutableBytes { p in
                // Device to host, standard, GET_DESCRIPTOR, type 0x0F (BOS).
                var req = IOUSBDevRequest(bmRequestType: 0x80, bRequest: 6, wValue: 0x0F00, wIndex: 0,
                                          wLength: UInt16(length), pData: p.baseAddress, wLenDone: 0)
                let r = table.DeviceRequest(dev, &req)
                done = Int(req.wLenDone)
                return r
            }
            return r == kIOReturnSuccess ? Array(buf.prefix(done)) : nil
        }
        guard let head = descriptor(5), head.count == 5, head[1] == 0x0F else { return nil }
        let total = Int(head[2]) | Int(head[3]) << 8
        guard total >= 5, total <= 1024, let all = descriptor(total) else { return nil }
        return Data(all)
    }

    /// One line per USB device on this Mac, drive or not: the speed it is linked at, what it says it
    /// supports and what the cable in the Mac's port is rated for. For `DriveManager --usb-links`.
    static func report() -> [String] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        func props(_ e: io_registry_entry_t) -> [String: Any] {
            var u: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(e, &u, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return [:] }
            return (u?.takeRetainedValue() as? [String: Any]) ?? [:]
        }
        var out: [String] = []
        while case let dev = IOIteratorNext(it), dev != 0 {
            defer { IOObjectRelease(dev) }
            let p = props(dev)
            var cable: Double?
            var cur = dev
            IOObjectRetain(cur)
            for _ in 0..<16 {
                var parent: io_registry_entry_t = 0
                let ok = IORegistryEntryGetParentEntry(cur, kIOServicePlane, &parent) == KERN_SUCCESS
                IOObjectRelease(cur)
                guard ok, parent != 0 else { cur = 0; break }
                cur = parent
                if let path = props(parent)["UsbIOPort"] as? String { cable = cableBps(path: path); break }
            }
            if cur != 0 { IOObjectRelease(cur) }
            let name = p["USB Product Name"] as? String ?? "USB device"
            let link = fmtLink((p["UsbLinkSpeed"] as? NSNumber)?.doubleValue) ?? "?"
            let can = read(dev, props: p).flatMap { maxBps(bos: $0) }
            out.append("\(name): linked at \(link), supports \(fmtLink(can) ?? "not stated"), cable \(fmtLink(cable).map { "rated " + $0 } ?? "not marked")")
        }
        return out
    }

    /// What the cable in a Mac's USB-C port is rated for, from the e-marker chip in its plug, in
    /// bits per second. Nil for a cable with no chip (most short USB-C cables, and every USB-A one)
    /// and for a drive with a fixed cable. `path` is the xHCI port's `UsbIOPort`.
    ///
    /// The Mac does not say what its own port can do: `SuperSpeedSignaling` on the port's USB3
    /// entry read "Gen 1" on a Mac Studio port that was linked at 10 Gb/s, so it is not used.
    static func cableBps(path: String) -> Double? {
        let port = IORegistryEntryFromPath(kIOMainPortDefault, path)
        guard port != 0 else { return nil }
        defer { IOObjectRelease(port) }
        var it: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(port, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        while case let e = IOIteratorNext(it), e != 0 {
            defer { IOObjectRelease(e) }
            var name = [CChar](repeating: 0, count: 128)
            IOObjectGetClass(e, &name)
            guard String(cString: name) == "IOPortTransportComponentCCUSBPDSOPp" else { continue }
            let meta = IORegistryEntryCreateCFProperty(e, "Metadata" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
            return cableBps(vdos: meta?["VDOs"] as? [Data] ?? [])
        }
        return nil
    }

    /// The USB speed in a cable's USB Power Delivery identity: the low three bits of its fourth
    /// data object (the cable VDO). A Thunderbolt 3 cable can say 10 Gb/s here and still carry
    /// 40 Gb/s of Thunderbolt, so this is only compared with USB links.
    static func cableBps(vdos: [Data]) -> Double? {
        guard vdos.count >= 4, vdos[3].count == 4 else { return nil }
        switch [UInt8](vdos[3])[0] & 0x7 {   // stored low byte first
        case 0: return 480e6
        case 1: return 5e9
        case 2: return 10e9
        case 3: return 40e9
        case 4: return 80e9
        default: return nil
        }
    }
}

/// One Thunderbolt or USB4 link on the way from the Mac to a drive.
struct TBLink: Codable, Hashable {
    var name: String        // the device at the far end
    var linkBps: Double
    var maxBps: Double?     // the fastest both ends say they support
}

/// The Thunderbolt devices on each of the Mac's ports and the speed each is linked at. These are
/// not among a disk's parents in the registry, so they are read by themselves and matched by port.
enum Thunderbolt {
    struct Node: Hashable {
        var vendor: String
        var model: String
        var parent: Int?    // index of the device it is plugged into; nil for the Mac itself
        var link: TBLink
    }

    /// Bits per second from a port's `Supported Link Speed` and `Supported Link Width`.
    /// Speed bits: 8 is 10 Gb/s a lane, 4 is 20, 2 is 40. Width bit 2 means two lanes.
    static func maxBps(speeds: Int, widths: Int) -> Double? {
        let lane: Double? = speeds & 2 != 0 ? 40e9 : speeds & 4 != 0 ? 20e9 : speeds & 8 != 0 ? 10e9 : nil
        return lane.map { $0 * (widths & 2 != 0 ? 2 : 1) }
    }

    /// The links between the Mac and one drive. A device whose name is in the drive's is the
    /// drive's own; failing that, the one device plugged into the Mac's port, if there is only one.
    static func path(in nodes: [Node], matching text: String) -> [TBLink] {
        let hay = text.lowercased()
        func chain(_ i: Int) -> [TBLink] {
            var out: [TBLink] = [], cur: Int? = i
            while let c = cur, out.count < 8 { out.insert(nodes[c].link, at: 0); cur = nodes[c].parent }
            return out
        }
        // The model names the device. The maker only does when no model matches, since two devices
        // from one maker can share a port.
        let own = nodes.indices.last { nodes[$0].model.count >= 3 && hay.contains(nodes[$0].model.lowercased()) }
            ?? nodes.indices.last { nodes[$0].vendor.count >= 4 && hay.contains(nodes[$0].vendor.lowercased()) }
        if let own { return chain(own) }
        // Not one of the Thunderbolt devices (a USB drive on a Thunderbolt hub): only the link
        // into the Mac's port is certain to be on its way.
        let roots = nodes.indices.filter { nodes[$0].parent == nil }
        return roots.count == 1 ? [nodes[roots[0]].link] : []
    }

    private static func props(_ e: io_registry_entry_t) -> [String: Any] {
        var u: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(e, &u, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return [:] }
        return (u?.takeRetainedValue() as? [String: Any]) ?? [:]
    }
    private static func children(_ e: io_registry_entry_t) -> [(io_registry_entry_t, String)] {
        var it: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(e, kIOServicePlane, &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [(io_registry_entry_t, String)] = []
        while case let c = IOIteratorNext(it), c != 0 {
            var b = [CChar](repeating: 0, count: 128); IOObjectGetClass(c, &b)
            out.append((c, String(cString: b)))
        }
        return out
    }
    /// The Thunderbolt devices plugged into a port, each with the properties of its own end of the
    /// link. In the registry a device hangs under its upstream port, which hangs under the port
    /// it is plugged into: Mac port, device's port, device.
    private static func devices(below port: io_registry_entry_t) -> [(io_registry_entry_t, [String: Any])] {
        var out: [(io_registry_entry_t, [String: Any])] = []
        for (c, cls) in children(port) {
            if cls.contains("IOThunderboltSwitch") { out.append((c, [:])); continue }
            if cls == "IOThunderboltPort" {
                let far = props(c)
                for (g, gcls) in children(c) {
                    if gcls.contains("IOThunderboltSwitch") { out.append((g, far)) } else { IOObjectRelease(g) }
                }
            }
            IOObjectRelease(c)
        }
        return out
    }
    private static func int(_ v: Any?) -> Int? { (v as? NSNumber)?.intValue }

    /// Every Thunderbolt device, keyed by the Mac's port number ("Socket ID").
    static func scan() -> [Int: [Node]] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOThunderboltSwitch"), &it) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(it) }
        var out: [Int: [Node]] = [:]
        func walk(_ sw: io_registry_entry_t, socket: Int?, parent: Int?, depth: Int) {
            guard depth < 8 else { return }
            for (port, cls) in children(sw) {
                defer { IOObjectRelease(port) }
                guard cls == "IOThunderboltPort" else { continue }
                let pp = props(port)
                let sock = socket ?? (pp["Socket ID"] as? String).flatMap { Int($0) }
                for (child, far) in devices(below: port) {
                    defer { IOObjectRelease(child) }
                    guard let sock else { continue }
                    let cp = props(child)
                    let near = maxBps(speeds: int(pp["Supported Link Speed"]) ?? 0, widths: int(pp["Supported Link Width"]) ?? 0)
                    let farMax = maxBps(speeds: int(far["Supported Link Speed"]) ?? 0, widths: int(far["Supported Link Width"]) ?? 0)
                    // "Link Bandwidth" counts in units of 100 Mb/s: 400 is 40 Gb/s.
                    guard let bw = [int(pp["Link Bandwidth"]), int(far["Link Bandwidth"])].compactMap({ $0 }).first(where: { $0 > 0 }) else { continue }
                    let vendor = cp["Device Vendor Name"] as? String ?? "", model = cp["Device Model Name"] as? String ?? ""
                    let name = "\(vendor) \(model)".trimmingCharacters(in: .whitespaces)
                    let both = [near, farMax].compactMap { $0 }
                    out[sock, default: []].append(Node(vendor: vendor, model: model, parent: parent,
                                                       link: TBLink(name: name.isEmpty ? "Thunderbolt device" : name, linkBps: Double(bw) * 1e8, maxBps: both.count == 2 ? both.min() : nil)))
                    walk(child, socket: sock, parent: out[sock]!.count - 1, depth: depth + 1)
                }
            }
        }
        while case let sw = IOIteratorNext(it), sw != 0 {
            defer { IOObjectRelease(sw) }
            if int(props(sw)["Depth"]) == 0 { walk(sw, socket: nil, parent: nil, depth: 0) }
        }
        return out
    }
}

/// A drive whose path to the Mac runs slower than it supports.
struct LinkFinding: Hashable {
    enum Cause: Hashable {
        case cableOrPort   // the two can't be told apart from the Mac
        case cable         // the cable's own chip says it can't carry more
        case hub           // a hub on the way, or its own cable
    }
    var cause: Cause
    var linkBps: Double       // the slowest link between the Mac and the drive
    var capableBps: Double    // what the drive's USB interface supports
    /// True when the slow link costs real speed: USB 2, or a speed test that fills the link.
    var confirmed: Bool
    var title: String
    var advice: String
}

enum LinkAdvisor {
    /// Roughly what a link carries to a disk, in MB/s: 40 at 480 Mb/s, 450 at 5 Gb/s, 1060 at 10 Gb/s.
    static func payloadMBs(_ bps: Double) -> Double {
        if bps < 5e9 { return bps / 8e6 * 0.67 }
        if bps < 10e9 { return bps / 8e6 * 0.72 }
        return bps / 8e6 * 0.85
    }

    /// Nil when nothing is known to hold the drive back. It stays quiet when the drive's interface
    /// does not say what it supports, when a hard disk has a link faster than any hard disk, and
    /// when a speed test shows the disk inside is well below what the link carries.
    static func finding(for d: Device, note: Note = Note()) -> LinkFinding? {
        guard d.connected else { return nil }
        return usbFinding(for: d, note: note) ?? thunderboltFinding(for: d, note: note)
    }

    private static func measuredLine(_ measured: Double, ceiling: Double, at: String) -> String {
        if measured > payloadMBs(ceiling) * 1.3 { return String(format: " It measured %.0f MB/s before, which this link can't carry.", measured) }
        if measured > 0 { return String(format: " Measured %.0f MB/s, about all a \(at) link carries.", measured) }
        return " Run a speed test to see whether the disk inside is fast enough for this to matter."
    }

    private static func usbFinding(for d: Device, note: Note) -> LinkFinding? {
        guard d.bus == "USB", let own = d.linkBps, let cap = d.maxLinkBps else { return nil }
        struct Link { var name: String; var bps: Double; var endMax: Double?; var isDrive: Bool }
        // Each link, Mac side first: one per hub, then the drive's own.
        var links = d.route.filter { $0.id.hasPrefix("hub:") }.compactMap { h in
            h.linkBps.map { Link(name: h.name, bps: $0, endMax: h.maxBps, isDrive: false) }
        }
        links.append(Link(name: d.model, bps: own, endMax: cap, isDrive: true))
        guard let ceiling = links.map(\.bps).min(), ceiling < cap else { return nil }
        if d.media == "HDD", ceiling >= 5e9 { return nil }
        let measured = max(note.readMBs ?? 0, note.writeMBs ?? 0)
        if measured > 0, measured < payloadMBs(ceiling) * 0.6 { return nil }

        let k = links.firstIndex { $0.bps == ceiling } ?? links.count - 1
        let link = links[k]
        let port = d.route.first { $0.id.hasPrefix("port:") }
        let upName = k == 0 ? (port?.name ?? "the port") : links[k - 1].name
        let upMax = k == 0 ? nil : links[k - 1].endMax
        let at = fmtLink(ceiling) ?? "", can = fmtLink(cap) ?? ""
        // The cable in the Mac's port carries every link behind it, so its rating bounds them all.
        let cable = port?.cableBps

        var cause = LinkFinding.Cause.cableOrPort
        var advice: String
        if let c = cable, c <= ceiling {
            cause = .cable
            advice = "The cable in \(port?.name ?? "the port") is rated for \(c < 5e9 ? "USB 2 only" : fmtLink(c) ?? at), by its own chip. Use one rated for \(can)."
            // A faster cable alone does not help when a hub on the way tops out at the same speed.
            if let hub = links.first(where: { !$0.isDrive && ($0.endMax ?? .infinity) <= ceiling }) {
                advice += " \(hub.name) tops out at \(at) too, so plug the drive straight into the Mac with that cable, or change the hub as well."
            }
        } else if ceiling < 5e9, links.count > 1, own < 5e9 {
            // A USB 3 hub shows a drive at USB 2 speed its USB 2 half, which is always 480 Mb/s,
            // so the slow piece can be the drive's cable, the hub's cable or the hub.
            advice = "It reaches the Mac at USB 2 speed through \(links[links.count - 2].name). Try another cable on the drive, then on the hub, or plug the drive straight into the Mac."
        } else if !link.isDrive, let m = link.endMax, m <= ceiling {
            cause = .hub
            advice = "\(link.name) tops out at \(at). Plug the drive straight into the Mac, or use a faster hub."
        } else if k > 0, let m = upMax, m <= ceiling {
            cause = .hub
            advice = "\(upName) tops out at \(at). Plug the drive straight into the Mac, or use a faster hub."
        } else if !link.isDrive {
            cause = .hub
            advice = "\(link.name) is linked at \(at). Plug the drive straight into the Mac, or check the hub's cable and the port it is in."
        } else if k > 0 {
            advice = "The drive links to \(upName) at \(at). Try another cable or another port on the hub."
        } else if let c = cable {
            advice = "The cable is rated for \(fmtLink(c) ?? can), so its rating is not the limit. Reseat the plug, then try another port."
        } else {
            advice = "The cable or the port holds it back. Try a cable rated for \(can), or another port."
            if ceiling < 5e9 { advice += " Many USB-C charging cables carry USB 2 only." }
        }
        if measured > 0 || ceiling >= 5e9 { advice += measuredLine(measured, ceiling: ceiling, at: at) }
        return LinkFinding(cause: cause, linkBps: ceiling, capableBps: cap, confirmed: ceiling < 5e9 || measured > 0,
                           title: "Linked at \(at), supports \(can)", advice: advice)
    }

    /// A Thunderbolt link running below what both of its ends support. For a USB drive on a
    /// Thunderbolt hub it only counts when the Thunderbolt link is no faster than the USB one.
    private static func thunderboltFinding(for d: Device, note: Note) -> LinkFinding? {
        let links = d.tbLinks ?? []
        // The most the whole path could carry: a link already at its own maximum caps every other one.
        guard let best = links.map({ $0.maxBps ?? $0.linkBps }).min(),
              let slow = links.filter({ $0.linkBps < best }).min(by: { $0.linkBps < $1.linkBps }) else { return nil }
        let cap = best
        if d.bus != "Thunderbolt", slow.linkBps > (d.linkBps ?? .infinity) { return nil }
        if d.media == "HDD" || !d.bays.isEmpty, slow.linkBps >= 10e9 { return nil }
        // PCIe through Thunderbolt carries about 2800 MB/s at 40 Gb/s.
        let room = slow.linkBps / 8e6 * 0.56
        let measured = max(note.readMBs ?? 0, note.writeMBs ?? 0)
        if measured > 0, measured < room * 0.6 { return nil }
        let at = fmtLink(slow.linkBps) ?? "", can = fmtLink(cap) ?? ""
        var advice = "The Thunderbolt link to \(slow.name) runs below what both ends support. The cable is the usual cause: try a shorter one, or one rated for \(can)."
        if measured > room * 1.3 { advice += String(format: " It measured %.0f MB/s before, which this link can't carry.", measured) }
        else if measured > 0 { advice += String(format: " Measured %.0f MB/s, about all a \(at) link carries.", measured) }
        else { advice += " Run a speed test to see whether the disk inside is fast enough for this to matter." }
        return LinkFinding(cause: .cableOrPort, linkBps: slow.linkBps, capableBps: cap, confirmed: measured > 0,
                           title: "Thunderbolt link at \(at), supports \(can)", advice: advice)
    }
}
