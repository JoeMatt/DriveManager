import SwiftUI

struct LED: View {
    var color: Color
    var body: some View {
        Circle().fill(color).frame(width: 10, height: 10).shadow(color: color == Palette.off ? .clear : color, radius: 4)
    }
}

struct Badge: View {
    var bucket: Bucket
    var body: some View {
        Text(bucket.label).font(.system(size: 10, weight: .bold, design: .monospaced)).kerning(0.8)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(bucket.color, in: RoundedRectangle(cornerRadius: 4)).foregroundStyle(.black).fixedSize()
    }
}

struct UsageBar: View {
    var fraction: Double?
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.4))
                if let f = fraction {
                    RoundedRectangle(cornerRadius: 3).fill(f > 0.9 ? Palette.bad : Palette.blue).frame(width: max(3, g.size.width * min(1, f)))
                }
            }.overlay(RoundedRectangle(cornerRadius: 3).stroke(Palette.line))
        }.frame(height: 8)
    }
}

struct VolumeRow: View {
    var v: Volume
    var compact = false
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Text(v.name).lineLimit(1).foregroundStyle(v.mount == nil ? Palette.dim : .white)
                Text(v.fs).foregroundStyle(v.fs == "exFAT" ? Palette.bad : Palette.dim)
                if v.roles.contains("Backup") { Text("TM").foregroundStyle(Palette.warn) }
                if v.mount == nil { Text("unmounted").foregroundStyle(Palette.off) }
            }.frame(width: compact ? 150 : 250, alignment: .leading)
            UsageBar(fraction: v.used.map { v.size > 0 ? Double($0) / Double(v.size) : 0 })
            Text("\(fmtBytes(v.used)) / \(fmtBytes(v.size))").foregroundStyle(Palette.dim).frame(width: 120, alignment: .trailing)
        }.font(.system(size: 11, design: .monospaced))
    }
}

struct BayStrip: View {
    var bays: [Bay]
    var body: some View {
        HStack(spacing: 4) {
            ForEach(bays) { b in
                VStack(spacing: 3) {
                    LED(color: b.ok ? Palette.ok : Palette.bad).scaleEffect(0.8)
                    Text(b.bytes > 0 ? fmtBytes(b.bytes).replacingOccurrences(of: " ", with: "") : "–").font(.system(size: 8, design: .monospaced))
                    Text(b.id).font(.system(size: 8, design: .monospaced)).foregroundStyle(Palette.dim)
                }
                .frame(width: 34, height: 44)
                .background(Palette.bg, in: RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(b.ok ? Palette.line : Palette.bad))
                .help("\(b.model) · \(b.status)")
            }
        }
    }
}

struct SpeedLabel: View {
    var note: Note
    var color: Color
    var body: some View {
        if let r = note.readMBs {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(r >= 1000 ? String(format: "%.1f", r / 1000) : String(format: "%.0f", r)).font(.system(size: 19, weight: .heavy, design: .monospaced)).foregroundStyle(color)
                Text(r >= 1000 ? "GB/s" : "MB/s").font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.dim)
            }.help("Measured read speed" + (note.writeMBs.map { String(format: " · write %.0f MB/s", $0) } ?? ""))
        } else {
            Text("—").font(.system(size: 19, weight: .heavy, design: .monospaced)).foregroundStyle(Palette.off).help("Speed not measured yet")
        }
    }
}

/// Volumes grouped the way they physically sit: per disk, per APFS container.
struct VolumeList: View {
    var device: Device
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(device.volumes) { VolumeRow(v: $0, compact: compact) }
            if device.volumes.isEmpty { Text("no volumes").font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.dim) }
        }
    }
}
