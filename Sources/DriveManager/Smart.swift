import Foundation

/// Reads SMART health from the usbsmart tool (drives in USB docks), when installed. Cached, because
/// each read wakes the drives.
enum Smart {
    private static let tool = "/Applications/USBSmart.app/Contents/MacOS/usbsmart"
    private static let lock = NSLock()
    private static var cache: [SmartDisk] = []
    private static var readAt = Date.distantPast

    private static var cachedDiskOwners: [String: String] = [:]

    static func read(diskOwners: [String: String], force: Bool = false) -> [SmartDisk] {
        lock.lock(); defer { lock.unlock() }
        if !force, diskOwners == cachedDiskOwners, Date().timeIntervalSince(readAt) < 600 { return cache }
        guard let data = Shell.run(tool, ["--json"]),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        cache = (j["drives"] as? [[String: Any]] ?? []).compactMap { d in
            guard let bsd = d["disk"] as? String, let r = d["report"] as? [String: Any] else { return nil }
            let attrs = (r["attributes"] as? [[String: Any]] ?? []).map {
                SmartAttr(id: ($0["id"] as? NSNumber)?.intValue ?? 0, name: $0["name"] as? String ?? "", display: $0["displayValue"] as? String ?? "",
                          value: ($0["value"] as? NSNumber)?.intValue, worst: ($0["worst"] as? NSNumber)?.intValue,
                          threshold: ($0["threshold"] as? NSNumber)?.intValue, raw: ($0["rawValue"] as? NSNumber)?.int64Value)
            }
            var test: SelfTestState?
            if let t = r["selfTest"], let raw = try? JSONSerialization.data(withJSONObject: t) { test = try? JSONDecoder().decode(SelfTestState.self, from: raw) }
            var disk = SmartDisk(disk: bsd, model: r["model"] as? String ?? "", verdict: r["verdict"] as? String ?? "unknown",
                             concerns: r["concerns"] as? [String] ?? [], issues: r["issues"] as? [String] ?? [], attrs: attrs,
                             driveId: r["driveId"] as? String, firmware: r["firmware"] as? String, capacity: (r["capacityBytes"] as? NSNumber)?.int64Value)
            disk.rotation = r["rotation"] as? String; disk.selfTest = test
            if let n = r["nvme"], let raw = try? JSONSerialization.data(withJSONObject: n) { disk.nvme = try? JSONDecoder().decode(NVMeHealth.self, from: raw) }
            return disk
        }
        cachedDiskOwners = diskOwners
        readAt = Date()
        return cache
    }

    /// Starts or stops a drive's own background self-test. Returns (worked, what the tool said).
    static func selfTest(disk: String, kind: String) -> (Bool, String) {
        guard FileManager.default.isExecutableFile(atPath: tool) else { return (false, "USBSmart is not installed.") }
        let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = [disk, "--selftest", kind]
        let out = Pipe(); p.standardOutput = out; p.standardError = out
        do { try p.run() } catch { return (false, error.localizedDescription) }
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        if text.contains("Unknown option --selftest") { return (false, "The installed USBSmart is too old for self-tests. It needs 0.5.0 or later.") }
        lock.lock(); readAt = .distantPast; lock.unlock()
        return (p.terminationStatus == 0, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    static var command: String { tool }
}
