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
    static let portMaxKey = "DriveManager Port Max"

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
    /// supports and what the Mac's port can do. For `DriveManager --usb-links`.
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
            var portMax: Double?
            var cur = dev
            IOObjectRetain(cur)
            for _ in 0..<16 {
                var parent: io_registry_entry_t = 0
                let ok = IORegistryEntryGetParentEntry(cur, kIOServicePlane, &parent) == KERN_SUCCESS
                IOObjectRelease(cur)
                guard ok, parent != 0 else { cur = 0; break }
                cur = parent
                if let path = props(parent)["UsbIOPort"] as? String { portMax = portMaxBps(path: path); break }
            }
            if cur != 0 { IOObjectRelease(cur) }
            let name = p["USB Product Name"] as? String ?? "USB device"
            let link = fmtLink((p["UsbLinkSpeed"] as? NSNumber)?.doubleValue) ?? "?"
            let can = read(dev, props: p).flatMap { maxBps(bos: $0) }
            out.append("\(name): linked at \(link), supports \(fmtLink(can) ?? "not stated"), Mac port \(fmtLink(portMax) ?? "not stated")")
        }
        return out
    }

    /// The fastest USB speed a Mac's own USB-C port can signal, from the port's entry in the
    /// registry (Apple silicon). Nil where the Mac does not say, such as USB-A ports and Intel Macs.
    static func portMaxBps(path: String) -> Double? {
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
            guard String(cString: name) == "IOPortTransportStateUSB3" else { continue }
            let v = IORegistryEntryCreateCFProperty(e, "SuperSpeedSignaling" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
            switch v?.intValue {
            case 1: return 5e9     // "Gen 1"
            case 2: return 10e9    // "Gen 2"
            default: return nil
            }
        }
        return nil
    }
}

/// A drive whose USB path runs slower than the drive's own USB interface supports.
struct LinkFinding: Hashable {
    enum Cause: Hashable {
        case cableOrPort   // the two can't be told apart from the Mac
        case port          // the Mac's port is the slower side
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
        guard d.connected, d.bus == "USB", let own = d.linkBps, let cap = d.maxLinkBps else { return nil }
        struct Link { var name: String; var bps: Double; var endMax: Double?; var isDrive: Bool }
        // Each link, Mac side first: one per hub, then the drive's own.
        var links = d.route.filter { $0.id.hasPrefix("hub:") }.compactMap { h in
            h.linkBps.map { Link(name: h.name, bps: $0, endMax: h.maxBps, isDrive: false) }
        }
        links.append(Link(name: d.model, bps: own, endMax: cap, isDrive: true))
        guard let ceiling = links.map(\.bps).min(), ceiling < cap else { return nil }
        if d.media == "HDD", ceiling >= 5e9 { return nil }
        let measured = max(note.readMBs ?? 0, note.writeMBs ?? 0)
        let fills = measured >= payloadMBs(ceiling) * 0.6
        if measured > 0, !fills { return nil }

        let k = links.firstIndex { $0.bps == ceiling } ?? links.count - 1
        let link = links[k]
        let port = d.route.first { $0.id.hasPrefix("port:") }
        let upName = k == 0 ? (port?.name ?? "the port") : links[k - 1].name
        let upMax = k == 0 ? port?.maxBps : links[k - 1].endMax
        let at = fmtLink(ceiling) ?? "", can = fmtLink(cap) ?? ""

        var cause = LinkFinding.Cause.cableOrPort
        var advice: String
        if ceiling < 5e9, links.count > 1, own < 5e9 {
            // A USB 3 hub shows a drive at USB 2 speed its USB 2 half, which is always 480 Mb/s,
            // so the slow piece can be the drive's cable, the hub's cable or the hub.
            advice = "It reaches the Mac at USB 2 speed through \(links[links.count - 2].name). Try another cable on the drive, then on the hub, or plug the drive straight into the Mac."
        } else if !link.isDrive, let m = link.endMax, m <= ceiling {
            cause = .hub
            advice = "\(link.name) tops out at \(at). Plug the drive straight into the Mac, or use a faster hub."
        } else if k > 0, let m = upMax, m <= ceiling {
            cause = .hub
            advice = "\(upName) tops out at \(at). Plug the drive straight into the Mac, or use a faster hub."
        } else if k == 0, let m = upMax, m <= ceiling {
            cause = .port
            advice = "\(upName) tops out at \(fmtLink(m) ?? at). Another cable will not change that."
        } else if !link.isDrive {
            cause = .hub
            advice = "\(link.name) is linked at \(at). Plug the drive straight into the Mac, or check the hub's cable and the port it is in."
        } else if k > 0 {
            advice = "The drive links to \(upName) at \(at). Try another cable or another port on the hub."
        } else {
            advice = "The cable or the port holds it back. Try a cable rated for \(can), or another port."
            if let m = upMax, m > ceiling { advice = "\(upName) can do \(fmtLink(m) ?? can), so suspect the cable first. Try one rated for \(can)." }
            if ceiling < 5e9 { advice += " Many USB-C charging cables carry USB 2 only." }
        }
        if measured > payloadMBs(ceiling) * 1.3 {
            advice += String(format: " It measured %.0f MB/s before, which this link can't carry.", measured)
        } else if measured > 0 {
            advice += String(format: " Measured %.0f MB/s, about all a \(at) link carries.", measured)
        } else if ceiling >= 5e9 {
            advice += " Run a speed test to see whether the disk inside is fast enough for this to matter."
        }
        return LinkFinding(cause: cause, linkBps: ceiling, capableBps: cap, confirmed: ceiling < 5e9 || measured > 0,
                           title: "Linked at \(at), supports \(can)", advice: advice)
    }
}
