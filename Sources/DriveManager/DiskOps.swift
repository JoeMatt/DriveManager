import Foundation
import DiskArbitration

/// Mount, unmount and eject through DiskArbitration. Never forces: a busy volume refuses.
enum DiskOps {
    private static let session: DASession = {
        let s = DASessionCreate(kCFAllocatorDefault)!
        DASessionSetDispatchQueue(s, DispatchQueue(label: "diskops"))
        return s
    }()

    private final class Box { let done: (String?) -> Void; init(_ d: @escaping (String?) -> Void) { done = d } }

    private static let callback: DADiskMountCallback = { _, dissenter, ctx in
        let box = Unmanaged<Box>.fromOpaque(ctx!).takeRetainedValue()
        if let dissenter {
            let status = DADissenterGetStatus(dissenter)
            let text = DADissenterGetStatusString(dissenter) as String?
            box.done(text ?? (status == kDAReturnBusy ? "The volume is in use." : status == kDAReturnNotPermitted || status == kDAReturnNotPrivileged ? "Not permitted without admin rights." : String(format: "Refused (0x%x).", status)))
        } else { box.done(nil) }
    }

    /// Returns nil on success, or a plain message saying why it was refused.
    static func run(_ op: Op, bsd: String) async -> String? {
        await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsd) else { c.resume(returning: "No such disk: \(bsd)"); return }
            let ctx = Unmanaged.passRetained(Box { c.resume(returning: $0) }).toOpaque()
            switch op {
            case .mount: DADiskMount(disk, nil, DADiskMountOptions(kDADiskMountOptionDefault), callback, ctx)
            case .unmount: DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionDefault), callback, ctx)
            case .unmountAll: DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionWhole), callback, ctx)
            case .eject: DADiskEject(disk, DADiskEjectOptions(kDADiskEjectOptionDefault), callback, ctx)
            }
        }
    }

    /// Where a volume is mounted right now, or nil.
    static func mountPoint(bsd: String) -> String? {
        guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsd),
              let about = DADiskCopyDescription(disk) as? [String: Any] else { return nil }
        return (about[kDADiskDescriptionVolumePathKey as String] as? URL)?.path
    }

    enum Op { case mount, unmount, unmountAll, eject }

    /// Unmounts every volume on each physical disk of a device, then ejects it.
    static func eject(disks: [String]) async -> String? {
        for d in disks {
            if let e = await run(.unmountAll, bsd: d) { return e }
            _ = await run(.eject, bsd: d)   // some bridges don't support eject; unmounted is enough
        }
        return nil
    }
}
