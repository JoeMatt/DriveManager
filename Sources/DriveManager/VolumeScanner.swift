import Foundation

/// Reads partitions, APFS containers and volumes from diskutil, plus free space for mounted volumes.
enum VolumeScanner {
    private static let hiddenRoles: Set<String> = ["Preboot", "Recovery", "VM", "Update", "xART", "Hardware", "Prelogin", "System"]

    private static func fsName(mount: String?, content: String) -> String {
        if let mount {
            var s = statfs()
            if statfs(mount, &s) == 0 {
                let t = withUnsafePointer(to: &s.f_fstypename) { $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) } }
                switch t { case "exfat": return "exFAT"; case "hfs": return "HFS+"; case "msdos": return "FAT"; case "ntfs": return "NTFS"; case "apfs": return "APFS"; default: return t }
            }
        }
        switch content {
        case "Apple_HFS": return "HFS+"
        case "Microsoft Basic Data", "Windows_NTFS": return "exFAT/NTFS"
        default: return content
        }
    }

    private static func usedBytes(mount: String?) -> Int64? {
        guard let mount else { return nil }
        var s = statfs()
        guard statfs(mount, &s) == 0 else { return nil }
        return Int64(s.f_blocks - s.f_bfree) * Int64(s.f_bsize)
    }

    /// Returns volumes keyed by the physical whole disk they live on.
    static func volumesByDisk() -> [String: [Volume]] {
        guard let list = Shell.plist("/usr/sbin/diskutil", ["list", "-plist"]),
              let all = list["AllDisksAndPartitions"] as? [[String: Any]] else { return [:] }
        let apfs = Shell.plist("/usr/sbin/diskutil", ["apfs", "list", "-plist"])
        var containerInfo: [String: [String: Any]] = [:]
        for c in apfs?["Containers"] as? [[String: Any]] ?? [] {
            if let ref = c["ContainerReference"] as? String { containerInfo[ref] = c }
        }
        // physical store partition -> container entry
        var containerForStore: [String: [String: Any]] = [:]
        for e in all {
            for s in e["APFSPhysicalStores"] as? [[String: Any]] ?? [] {
                if let id = s["DeviceIdentifier"] as? String { containerForStore[id] = e }
            }
        }
        var out: [String: [Volume]] = [:]
        for e in all {
            guard let disk = e["DeviceIdentifier"] as? String, let parts = e["Partitions"] as? [[String: Any]], e["APFSVolumes"] == nil else { continue }
            var vols: [Volume] = []
            for p in parts {
                guard let pid = p["DeviceIdentifier"] as? String, let content = p["Content"] as? String else { continue }
                if content == "Apple_APFS", let c = containerForStore[pid], let cref = c["DeviceIdentifier"] as? String {
                    let info = containerInfo[cref]
                    var roles: [String: [String]] = [:]
                    for v in info?["Volumes"] as? [[String: Any]] ?? [] {
                        if let id = v["DeviceIdentifier"] as? String { roles[id] = v["Roles"] as? [String] ?? [] }
                    }
                    let csize = (c["Size"] as? NSNumber)?.int64Value ?? 0
                    let cvols = c["APFSVolumes"] as? [[String: Any]] ?? []
                    for v in cvols {
                        guard let vid = v["DeviceIdentifier"] as? String else { continue }
                        let r = roles[vid] ?? []
                        if vid.split(separator: "s").count > 3 { continue }   // sealed system snapshot
                        if !hiddenRoles.isDisjoint(with: r) { continue }
                        let nm = v["VolumeName"] as? String ?? vid
                        vols.append(Volume(id: vid, name: r == ["Data"] && nm == "Data" ? "Macintosh HD" : nm, fs: "APFS", size: csize,
                                           used: (v["CapacityInUse"] as? NSNumber)?.int64Value, mount: v["MountPoint"] as? String,
                                           container: cref, roles: r, disk: disk, uuid: v["VolumeUUID"] as? String))
                    }
                } else if !["EFI", "Apple_APFS_ISC", "Apple_APFS_Recovery", "Apple_Boot", "Apple_partition_map", "Apple_Free", "Microsoft Reserved"].contains(content) {
                    let mount = p["MountPoint"] as? String
                    vols.append(Volume(id: pid, name: p["VolumeName"] as? String ?? "(no name)", fs: fsName(mount: mount, content: content),
                                       size: (p["Size"] as? NSNumber)?.int64Value ?? 0, used: usedBytes(mount: mount), mount: mount,
                                       container: nil, roles: [], disk: disk, uuid: p["VolumeUUID"] as? String))
                }
            }
            out[disk] = vols
        }
        return out
    }
}
