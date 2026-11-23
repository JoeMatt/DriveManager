import Foundation

/// Reads SMART health from the usbsmart tool (drives in USB docks), when installed. Cached, because
/// each read wakes the drives.
enum Smart {
    private static let tool = "/Applications/USBSmart.app/Contents/MacOS/usbsmart"
    private static let lock = NSLock()
    private static var cache: [SmartDisk] = []
    private static var readAt = Date.distantPast

    static func read(force: Bool = false) -> [SmartDisk] {
        lock.lock(); defer { lock.unlock() }
        if !force, Date().timeIntervalSince(readAt) < 600 { return cache }
        guard let data = Shell.run(tool, ["--json"]),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return cache }
        cache = (j["drives"] as? [[String: Any]] ?? []).compactMap { d in
            guard let disk = d["disk"] as? String, let r = d["report"] as? [String: Any] else { return nil }
            let attrs = (r["attributes"] as? [[String: Any]] ?? []).map {
                SmartAttr(id: ($0["id"] as? NSNumber)?.intValue ?? 0, name: $0["name"] as? String ?? "", display: $0["displayValue"] as? String ?? "")
            }
            return SmartDisk(disk: disk, model: r["model"] as? String ?? "", verdict: r["verdict"] as? String ?? "unknown",
                             concerns: r["concerns"] as? [String] ?? [], issues: r["issues"] as? [String] ?? [], attrs: attrs)
        }
        readAt = Date()
        return cache
    }
}
