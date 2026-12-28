import SwiftUI
import AppKit

/// The watch-face looks: a black tile, one dominant value in bold rounded numerals, a ring or
/// bar gauge in one strong colour, and small readouts in the corners. Drawn on the same 824
/// point tile as the other styles.
struct FinderIconWatchArt: View {
    var content: FinderIconContent
    var picture: NSImage?
    var detail: FinderIconArt.Detail
    var style: FinderIconStyle

    private let dim = Color(white: 0.62)

    private var used: Int { content.usedPercent ?? 0 }

    /// One strong colour for the gauge and the labels. Standard goes by how full the volume is.
    private var accent: Color {
        if used > 90 { return Color(red: 1.0, green: 0.23, blue: 0.33) }
        switch content.accent ?? .auto {
        case .auto: return used >= 75 ? Color(red: 1.0, green: 0.62, blue: 0.04) : Color(red: 0.6, green: 0.96, blue: 0.1)
        case .blue: return Color(red: 0.12, green: 0.82, blue: 1.0)
        case .green: return Color(red: 0.6, green: 0.96, blue: 0.1)
        case .orange: return Color(red: 1.0, green: 0.62, blue: 0.04)
        case .purple: return Color(red: 0.75, green: 0.48, blue: 1.0)
        case .pink: return Color(red: 1.0, green: 0.2, blue: 0.45)
        case .graphite: return Color(white: 0.8)
        }
    }

    private var healthColor: Color? {
        switch content.health {
        case .ok?: Color(red: 0.2, green: 0.9, blue: 0.35)
        case .warn?: Color(red: 1.0, green: 0.8, blue: 0.0)
        case .bad?: Color(red: 1.0, green: 0.23, blue: 0.33)
        case nil: nil
        }
    }

    /// "1.2 TB" as its number and its unit, to set them at different sizes.
    private var freeParts: (number: String, unit: String)? {
        guard let free = content.free else { return nil }
        let parts = free.split(separator: " ", maxSplits: 1).map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : (free, "")
    }

    private func rounded(_ size: CGFloat, _ weight: Font.Weight = .heavy) -> Font { .system(size: size, weight: weight, design: .rounded) }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 190, style: .continuous).fill(Color.black)
            RoundedRectangle(cornerRadius: 190, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 6)
            layout
        }
    }

    @ViewBuilder private var layout: some View {
        if detail == .small {
            small
        } else {
            switch style {
            case .activity: activity
            case .dial: dial
            default: modular
            }
        }
    }

    // MARK: Parts

    /// A ring gauge. `sweep` is the part of the circle it covers: 1 for a closed ring, 0.75 for
    /// a dial left open at the bottom.
    private func ring(width: CGFloat, sweep: Double = 1) -> some View {
        let turn = Angle.degrees(sweep == 1 ? -90 : 135)
        let filled = max(0.02, Double(used) / 100) * sweep
        return ZStack {
            Circle().trim(from: 0, to: sweep).stroke(accent.opacity(0.24), style: StrokeStyle(lineWidth: width, lineCap: .round))
            Circle().trim(from: 0, to: filled).stroke(accent, style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        .rotationEffect(turn)
        .padding(width / 2)
    }

    private func symbol(_ size: CGFloat) -> some View {
        Image(systemName: content.connectionSymbol).font(.system(size: size, weight: .bold)).foregroundStyle(accent)
    }

    @ViewBuilder private func healthDot(_ size: CGFloat) -> some View {
        if let healthColor { Circle().fill(healthColor).frame(width: size, height: size) }
    }

    @ViewBuilder private var face: some View {
        if content.hardware, let picture {
            Image(nsImage: picture).resizable().interpolation(.high).scaledToFit()
        } else {
            GenericIconView(icon: content.generic)
        }
    }

    /// The readouts in the four corners, outside a ring: connection, health, link and speed.
    private func corners(texts: Bool) -> some View {
        VStack {
            HStack(alignment: .top) {
                if content.connection != nil { symbol(texts ? 96 : 120) }
                Spacer()
                healthDot(texts ? 64 : 84)
            }
            Spacer()
            if texts {
                HStack(alignment: .bottom) {
                    if let link = content.link { cornerText(link, .leading) }
                    Spacer()
                    if let measured = content.measured { cornerText(measured, .trailing) }
                }
            }
        }
        .padding(texts ? 58 : 64)
    }

    /// "10 Gb/s" as a number over its unit, the way a watch corner sets them.
    private func cornerText(_ text: String, _ alignment: HorizontalAlignment) -> some View {
        let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
        return VStack(alignment: alignment, spacing: -6) {
            Text(parts[0]).font(rounded(70)).foregroundStyle(.white)
            if parts.count > 1 { Text(parts[1].uppercased()).font(rounded(38, .bold)).foregroundStyle(dim) }
        }
        .lineLimit(1).fixedSize()
    }

    // MARK: 16 to 64 pixels: the gauge alone

    private var small: some View {
        ZStack {
            if content.usedPercent != nil {
                ring(width: 150).padding(70)
                if content.connection != nil { symbol(250) }
            } else if content.connection != nil {
                symbol(420)
            } else {
                face.padding(120).background(Color.white, in: Circle()).padding(70)
            }
        }
    }

    // MARK: Modular: the value large, a bar under it

    private var modular: some View {
        let full = detail == .full
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 22) {
                if let connection = content.connection {
                    symbol(full ? 76 : 120)
                    if full { Text(connection.uppercased()).font(rounded(64)).foregroundStyle(accent) }
                }
                Spacer(minLength: 0)
                if full, let link = content.link { Text(link).font(rounded(60, .bold)).foregroundStyle(.white) }
                healthDot(full ? 56 : 84)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: -24) {
                    if let free = freeParts {
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            Text(free.number).font(rounded(full ? 280 : 320)).foregroundStyle(.white)
                            Text(free.unit).font(rounded(full ? 120 : 140)).foregroundStyle(accent)
                        }
                        .lineLimit(1).minimumScaleFactor(0.4)
                        if full { Text("FREE").font(rounded(58, .bold)).foregroundStyle(dim).padding(.leading, 8) }
                    } else {
                        Text(content.nickname.isEmpty ? content.model : content.nickname).font(rounded(150)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.4)
                    }
                }
                Spacer(minLength: 0)
                if full, content.hardware {
                    face.padding(26).frame(width: 220, height: 220).background(Color.white, in: Circle())
                }
            }
            Spacer(minLength: 0)
            if content.usedPercent != nil {
                GeometryReader { box in
                    ZStack(alignment: .leading) {
                        Capsule().fill(accent.opacity(0.24))
                        Capsule().fill(accent).frame(width: max(box.size.height, box.size.width * CGFloat(used) / 100))
                    }
                }
                .frame(height: full ? 84 : 120)
            }
            if full, content.measured != nil || !content.tags.isEmpty {
                HStack(spacing: 24) {
                    if let measured = content.measured { Text(measured).font(rounded(54, .bold)).foregroundStyle(.white) }
                    Spacer(minLength: 0)
                    Text(content.tags.prefix(2).map { "#" + $0 }.joined(separator: " ")).font(rounded(50, .bold)).foregroundStyle(accent)
                }
                .lineLimit(1).minimumScaleFactor(0.5).padding(.top, 26)
            }
        }
        .padding(.horizontal, 72).padding(.vertical, full ? 64 : 76)
    }

    // MARK: Rings: how full, as a closed ring

    private var activity: some View {
        let full = detail == .full
        return ZStack {
            ring(width: full ? 104 : 124).padding(full ? 96 : 60)
            VStack(spacing: -18) {
                if content.usedPercent != nil {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(used)").font(rounded(full ? 220 : 260)).foregroundStyle(.white)
                        Text("%").font(rounded(full ? 100 : 120)).foregroundStyle(accent)
                    }
                    if full, let free = content.free { Text(free + " free").font(rounded(56, .bold)).foregroundStyle(dim) }
                } else {
                    face.padding(60).frame(width: 330, height: 330).background(Color.white, in: Circle())
                }
            }
            .lineLimit(1).minimumScaleFactor(0.5).frame(width: 400)
            corners(texts: full)
        }
    }

    // MARK: Dial: the picture inside an open gauge, the free space under it

    private var dial: some View {
        let full = detail == .full
        return ZStack {
            ring(width: full ? 84 : 104, sweep: 0.75).padding(full ? 92 : 56)
            face.padding(54).frame(width: full ? 370 : 400, height: full ? 370 : 400).background(Color.white, in: Circle())
                .offset(y: -20)
            VStack {
                Spacer()
                if let free = freeParts {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(free.number).font(rounded(full ? 120 : 170)).foregroundStyle(.white)
                        Text(free.unit).font(rounded(full ? 64 : 90)).foregroundStyle(accent)
                    }
                    .lineLimit(1).minimumScaleFactor(0.5).frame(width: full ? 300 : 420)
                }
            }
            .padding(.bottom, full ? 52 : 30)
            corners(texts: full)
        }
    }
}
