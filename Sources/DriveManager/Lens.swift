import SwiftUI

enum Palette {
    static let bg = Color(red: 0.043, green: 0.055, blue: 0.067)
    static let panel = Color(red: 0.078, green: 0.102, blue: 0.125)
    static let panel2 = Color(red: 0.106, green: 0.137, blue: 0.169)
    static let line = Color(red: 0.165, green: 0.204, blue: 0.247)
    static let dim = Color(red: 0.52, green: 0.58, blue: 0.64)
    static let ok = Color(red: 0.24, green: 0.86, blue: 0.52)
    static let warn = Color(red: 1.0, green: 0.69, blue: 0.13)
    static let bad = Color(red: 1.0, green: 0.35, blue: 0.32)
    static let blue = Color(red: 0.35, green: 0.69, blue: 1.0)
    static let purple = Color(red: 0.78, green: 0.57, blue: 0.92)
    static let gray = Color(red: 0.60, green: 0.65, blue: 0.70)
    static let off = Color(red: 0.34, green: 0.39, blue: 0.44)
}

struct Bucket: Hashable {
    var order: Int
    var label: String
    var color: Color
}

/// A lens answers one question about every drive. Each view colours and groups by the active lens.
enum Lens: String, CaseIterable, Identifiable {
    case role = "Role", tag = "Tag", speed = "Speed", free = "Free space", filesystem = "Filesystem", connection = "Connection"
    var id: String { rawValue }

    func bucket(_ d: Device, _ n: Note) -> Bucket {
        switch self {
        case .tag:
            guard let t = n.tags?.first else { return Bucket(order: 999, label: "UNTAGGED", color: Palette.off) }
            let colors = [Palette.blue, Palette.ok, Palette.purple, Palette.warn, Palette.gray, Palette.bad]
            let h = abs(t.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 9973 })
            return Bucket(order: h, label: t.uppercased(), color: colors[h % colors.count])
        case .role:
            if !d.connected && n.role == .unset { return Bucket(order: 7, label: "NOT PLUGGED IN", color: Palette.off) }
            switch n.role {
            case .core: return Bucket(order: 0, label: n.role.label, color: Palette.purple)
            case .keep: return Bucket(order: 1, label: n.role.label, color: Palette.ok)
            case .portable: return Bucket(order: 2, label: n.role.label, color: Palette.blue)
            case .drawer: return Bucket(order: 3, label: n.role.label, color: Palette.gray)
            case .attention: return Bucket(order: 4, label: n.role.label, color: Palette.warn)
            case .retire: return Bucket(order: 5, label: n.role.label, color: Palette.bad)
            case .unset: return Bucket(order: 6, label: n.role.label, color: Palette.off)
            }
        case .speed:
            guard let r = n.readMBs else { return Bucket(order: 4, label: "NOT MEASURED", color: Palette.off) }
            if r >= 2000 { return Bucket(order: 0, label: "OVER 2 GB/s", color: Palette.purple) }
            if r >= 500 { return Bucket(order: 1, label: "0.5 – 2 GB/s", color: Palette.ok) }
            if r >= 100 { return Bucket(order: 2, label: "100 – 500 MB/s", color: Palette.warn) }
            return Bucket(order: 3, label: "UNDER 100 MB/s", color: Palette.bad)
        case .free:
            guard let f = d.freeFraction else { return Bucket(order: 3, label: "UNKNOWN", color: Palette.off) }
            if f < 0.10 { return Bucket(order: 0, label: "NEARLY FULL", color: Palette.bad) }
            if f < 0.50 { return Bucket(order: 1, label: "10 – 50% FREE", color: Palette.warn) }
            return Bucket(order: 2, label: "OVER 50% FREE", color: Palette.ok)
        case .filesystem:
            let kinds = Set(d.volumes.map(\.fs))
            if kinds.isEmpty { return Bucket(order: 5, label: "NO VOLUMES", color: Palette.off) }
            if kinds.count > 1 { return Bucket(order: 3, label: "MIXED", color: Palette.warn) }
            switch kinds.first! {
            case "APFS": return Bucket(order: 0, label: "APFS", color: Palette.blue)
            case "HFS+": return Bucket(order: 1, label: "HFS+", color: Palette.purple)
            case "exFAT": return Bucket(order: 2, label: "exFAT", color: Palette.bad)
            default: return Bucket(order: 4, label: kinds.first!.uppercased(), color: Palette.gray)
            }
        case .connection:
            if !d.connected { return Bucket(order: 6, label: "NOT PLUGGED IN", color: Palette.off) }
            if d.bus == "Internal" { return Bucket(order: 0, label: "INTERNAL", color: Palette.purple) }
            if d.bus == "Thunderbolt" { return Bucket(order: 1, label: "THUNDERBOLT", color: Palette.blue) }
            guard let l = d.linkBps else { return Bucket(order: 5, label: d.bus.uppercased(), color: Palette.gray) }
            if l >= 10e9 { return Bucket(order: 2, label: "USB 10 Gb/s", color: Palette.ok) }
            if l >= 5e9 { return Bucket(order: 3, label: "USB 5 Gb/s", color: Palette.warn) }
            return Bucket(order: 4, label: "USB 2", color: Palette.bad)
        }
    }
}

extension Device {
    var linkLabel: String {
        if !connected { return "not plugged in" }
        if bus == "USB" { return "USB " + (fmtLink(linkBps) ?? "") }
        return bus
    }
    func health(_ n: Note) -> Color {
        if !connected { return Palette.off }
        if !alerts.isEmpty || bays.contains(where: { !$0.ok }) || n.role == .retire || (smart ?? []).contains(where: { $0.verdict == "failed" || !$0.issues.isEmpty }) { return Palette.bad }
        if n.role == .attention || LinkAdvisor.finding(for: self, note: n)?.confirmed == true || (smart ?? []).contains(where: { !$0.concerns.isEmpty }) || volumes.contains(where: { v in v.used.map { v.size > 0 && Double($0) / Double(v.size) > 0.9 } ?? false }) { return Palette.warn }
        return Palette.ok
    }
}
