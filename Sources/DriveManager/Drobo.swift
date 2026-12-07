import Foundation

/// Reads bay and health status from the Drobo command-line tool, when installed.
enum Drobo {
    static let app = URL(fileURLWithPath: "/Applications/DroboDriverKit.app")
    static var installed: Bool { FileManager.default.fileExists(atPath: app.path) }
    static func apply(to d: inout Device) {
        guard let data = Shell.run("/Applications/DroboDriverKit.app/Contents/MacOS/drobo", ["all", "--json"]),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let dev = j["device"] as? [String: Any] {
            d.alerts = dev["alerts"] as? [String] ?? []
            if let t = (dev["totalBytes"] as? NSNumber)?.int64Value, t > 0 { d.size = t }
            d.usedOverride = (dev["usedBytes"] as? NSNumber)?.int64Value
            d.serial = dev["serial"] as? String ?? d.serial
            d.drobo = DroboStatus(status: dev["status"] as? String, firmware: dev["firmware"] as? String, rebuilding: dev["rebuilding"] as? Bool,
                                  blocksLeft: (dev["blocksLeft"] as? NSNumber)?.int64Value, dualRedundancy: dev["dualDiskRedundancy"] as? Bool,
                                  spinDownMinutes: (dev["spinDownMinutes"] as? NSNumber)?.intValue, temperatureC: (dev["temperatureC"] as? NSNumber)?.intValue,
                                  uptimeSeconds: (dev["uptimeSeconds"] as? NSNumber)?.int64Value, fanLevels: dev["fanLevels"] as? [Int])
        }
        d.bays = (j["drives"] as? [[String: Any]] ?? []).map {
            let status = $0["status"] as? String ?? ""
            let empty = $0["empty"] as? Bool ?? false
            return Bay(id: $0["bay"] as? String ?? "?", model: empty ? "empty" : ($0["model"] as? String ?? ""),
                       bytes: ($0["bytes"] as? NSNumber)?.int64Value ?? 0, status: status,
                       ok: !status.lowercased().contains("fail") && !status.lowercased().contains("bad"))
        }
        d.media = "HDD"
        if let h = Shell.run("/Applications/DroboDriverKit.app/Contents/MacOS/drobo", ["history", "--json"]),
           let hj = try? JSONSerialization.jsonObject(with: h) as? [String: Any] { d.advice = hj["advice"] as? String }
    }
}
