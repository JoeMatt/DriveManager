import AppKit
import SwiftUI

// The Apps and Log parts of the Network tab: who is listening, who is connected, and what changed.

@MainActor
final class NetworkActivityStore: ObservableObject {
    static let shared = NetworkActivityStore()
    @Published var activity: NetActivity?
    /// Newest first. Kept in memory only, and only while the Network tab is open.
    @Published var log: [NetEvent] = []
    /// Bytes per second in and out by program name, from the last two samples.
    @Published var rates: [String: [Double]] = [:]
    private var sampling = false
    private var nextEvent = 1

    func sample() {
        guard !sampling else { return }
        sampling = true
        Task.detached(priority: .utility) {
            let found = NetworkActivityScanner.sample()
            await MainActor.run { self.sampling = false; self.take(found) }
        }
    }

    func take(_ found: NetActivity) {
        if let old = activity {
            let events = NetworkActivityParse.events(from: old, to: found, next: nextEvent)
            nextEvent += events.count
            if !events.isEmpty { log = Array((events.reversed() + log).prefix(1000)) }
            let seconds = max(0.5, found.sampledAt.timeIntervalSince(old.sampledAt))
            let before = Dictionary(old.apps.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            var next: [String: [Double]] = [:]
            for app in found.apps {
                guard let b = before[app.name] else { continue }
                // A closed socket takes its count with it, so a total can fall: that is not traffic.
                next[app.name] = [app.rx >= b.rx ? Double(app.rx - b.rx) / seconds : 0, app.tx >= b.tx ? Double(app.tx - b.tx) / seconds : 0]
            }
            rates = next
        }
        activity = found
    }
}

private func rounded(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .rounded) }

private func fmtRate(_ bytesPerSecond: Double) -> String {
    bytesPerSecond < 1 ? "0" : bytesPerSecond >= 1e6 ? String(format: "%.1f MB/s", bytesPerSecond / 1e6) : String(format: "%.0f kB/s", max(1, bytesPerSecond / 1e3))
}

enum NetAppFilter: String, CaseIterable, Identifiable {
    case reachable = "Open to the network", listening = "Listening", all = "Everything"
    var id: String { rawValue }
    func keeps(_ app: NetApp) -> Bool {
        switch self {
        case .reachable: !app.openPorts.isEmpty
        case .listening: !app.ports.isEmpty
        case .all: true
        }
    }
}

struct NetworkAppsView: View {
    @ObservedObject private var store = NetworkActivityStore.shared
    @AppStorage("network.appFilter") private var filter = NetAppFilter.listening
    @AppStorage("network.hideSystem") private var hideSystem = false

    var body: some View {
        if let activity = store.activity {
            ZoomScroll("network.apps") {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        Picker("Show", selection: $filter) { ForEach(NetAppFilter.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).fixedSize()
                        Toggle("Hide what ships with macOS", isOn: $hideSystem).toggleStyle(.checkbox)
                    }
                    NetworkAppsList(activity: activity, rates: store.rates, filter: filter, hideSystem: hideSystem)
                }
                .padding(24).frame(maxWidth: 1100, alignment: .leading).frame(maxWidth: .infinity)
            }
        } else {
            ProgressView("Reading sockets…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The list itself, with no scrolling or controls, so it can also be drawn to an image.
struct NetworkAppsList: View {
    var activity: NetActivity
    var rates: [String: [Double]] = [:]
    var filter = NetAppFilter.listening
    var hideSystem = false
    @State private var open: Set<String> = []

    var body: some View {
        let all = activity.apps
        let shown = all.filter { filter.keeps($0) && !(hideSystem && $0.system) }
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                tile("\(all.filter { !$0.openPorts.isEmpty }.count)", "apps open to the network", Palette.warn)
                tile("\(Set(all.flatMap(\.openPorts)).count)", "ports others can reach", Palette.warn)
                tile("\(activity.connectionCount)", "connections", Palette.blue)
                tile("\(activity.socketCount)", "sockets", Palette.gray)
            }
            ForEach(shown) { app in row(app) }
            if shown.isEmpty { Text("Nothing to show with this filter.").font(rounded(13)).foregroundStyle(Palette.dim) }
            Text("Sampled every few seconds with nettop, so a connection shorter than that can be missed. UDP has no listening state: a UDP port below 49152 is counted as open. Whether the firewall lets a connection in is decided per app and is not shown here.")
                .font(rounded(11)).foregroundStyle(Palette.off).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tile(_ value: String, _ label: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(rounded(30, .bold)).foregroundStyle(tint)
            Text(label.uppercased()).font(rounded(10, .bold)).kerning(0.8).foregroundStyle(Palette.dim)
        }
        .padding(.horizontal, 16).padding(.vertical, 10).frame(minWidth: 170, alignment: .leading)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func row(_ app: NetApp) -> some View {
        let tint = !app.openPorts.isEmpty ? Palette.warn : !app.ports.isEmpty ? Palette.gray : Palette.blue
        let rate = rates[app.name]
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                NetAppIcon(app: app, tint: tint)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(app.name).font(rounded(16, .bold)).lineLimit(1)
                        if app.pids.count > 1 { Text("×\(app.pids.count)").font(rounded(11, .bold)).foregroundStyle(Palette.dim) }
                        if app.system { Text("macOS").font(rounded(9, .heavy)).padding(.horizontal, 6).padding(.vertical, 2).background(Palette.line, in: Capsule()).foregroundStyle(Palette.dim) }
                    }
                    Text("\(app.ports.count) listening · \(app.connections.count) connection\(app.connections.count == 1 ? "" : "s") · \(app.sockets.count) socket\(app.sockets.count == 1 ? "" : "s")")
                        .font(rounded(12)).foregroundStyle(Palette.dim)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("↓ \(fmtCount(app.rx) ?? "0")   ↑ \(fmtCount(app.tx) ?? "0")").font(rounded(13, .semibold))
                    if let rate, rate[0] + rate[1] >= 1 { Text("now ↓ \(fmtRate(rate[0]))  ↑ \(fmtRate(rate[1]))").font(rounded(11)).foregroundStyle(Palette.ok) }
                }
            }
            if !app.ports.isEmpty {
                FlowRow(spacing: 6) {
                    ForEach(app.ports) { p in
                        let open = p.reach != .thisMac
                        HStack(spacing: 5) {
                            Text(p.label).font(rounded(12, .bold))
                            Text(p.reach.label).font(rounded(11)).opacity(0.75)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .foregroundStyle(open ? Color.black : Palette.dim)
                        .background(open ? Palette.warn : Palette.line.opacity(0.6), in: Capsule())
                    }
                }
            }
            if open.contains(app.id) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(app.connections.sorted { $0.rx + $0.tx > $1.rx + $1.tx }.prefix(40).enumerated()), id: \.offset) { _, s in
                        HStack(spacing: 8) {
                            Text(s.proto.uppercased()).frame(width: 40, alignment: .leading).foregroundStyle(Palette.dim)
                            Text("\(s.remote ?? "?"):\(s.remotePort.map(String.init) ?? "?")").lineLimit(1).textSelection(.enabled)
                            Spacer(minLength: 8)
                            Text(s.interface ?? "").foregroundStyle(Palette.dim)
                            Text("↓ \(fmtCount(s.rx) ?? "0")  ↑ \(fmtCount(s.tx) ?? "0")").frame(width: 170, alignment: .trailing).foregroundStyle(Palette.dim)
                        }.font(.system(size: 11, design: .monospaced))
                    }
                    if app.connections.isEmpty { Text("No connections now.").font(rounded(11)).foregroundStyle(Palette.dim) }
                    if app.connections.count > 40 { Text("and \(app.connections.count - 40) more").font(rounded(11)).foregroundStyle(Palette.dim) }
                    Text("Process \(app.pids.map(String.init).joined(separator: ", "))" + (app.path.map { " · \($0)" } ?? "")).font(rounded(11)).foregroundStyle(Palette.off).lineLimit(2)
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(tint.opacity(0.35)))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onTapGesture { if open.contains(app.id) { open.remove(app.id) } else { open.insert(app.id) } }
        .help("Click to show its connections")
    }
}

private struct NetAppIcon: View {
    var app: NetApp
    var tint: Color
    var body: some View {
        if let path = app.path, path.hasSuffix(".app") {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 38, height: 38)
        } else {
            Image(systemName: app.system ? "gearshape.fill" : "terminal.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(.black)
                .frame(width: 38, height: 38).background(tint, in: Circle())
        }
    }
}

/// Lays its children out left to right and wraps to the next line when the row is full.
private struct FlowRow: SwiftUI.Layout {
    var spacing: CGFloat = 6

    private func rows(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, origins: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        var origins: [CGPoint] = []
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + line), origins)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        rows(subviews, width: proposal.width ?? .greatestFiniteMagnitude).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let origins = rows(subviews, width: bounds.width).origins
        for (view, origin) in zip(subviews, origins) {
            view.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), anchor: .topLeading, proposal: .unspecified)
        }
    }
}

struct NetworkLogView: View {
    @ObservedObject private var store = NetworkActivityStore.shared

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                Text("Connections and listening ports as they come and go, newest first. Kept while this tab is open, up to 1,000 lines. Sampled every few seconds, so a connection shorter than that can be missed.")
                    .font(rounded(12)).foregroundStyle(Palette.dim).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
                if store.log.isEmpty { Text("Nothing has changed since the tab was opened.").font(rounded(13)).foregroundStyle(Palette.dim) }
                ForEach(store.log) { e in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(e.at.formatted(date: .omitted, time: .standard)).foregroundStyle(Palette.dim).frame(width: 90, alignment: .leading)
                        Image(systemName: symbol(e.kind)).foregroundStyle(color(e.kind)).frame(width: 16)
                        Text(e.app).bold().frame(width: 180, alignment: .leading).lineLimit(1)
                        Text(verb(e.kind) + " " + e.text).textSelection(.enabled).lineLimit(1)
                        Spacer(minLength: 0)
                    }.font(.system(size: 12, design: .monospaced))
                }
            }
            .padding(24).frame(maxWidth: 1100, alignment: .leading).frame(maxWidth: .infinity)
        }
    }

    private func symbol(_ k: NetEvent.Kind) -> String {
        switch k { case .opened: "arrow.up.right.circle.fill"; case .closed: "xmark.circle"; case .listening: "ear.fill"; case .stopped: "ear" }
    }
    private func color(_ k: NetEvent.Kind) -> Color {
        switch k { case .opened: Palette.blue; case .closed: Palette.off; case .listening: Palette.warn; case .stopped: Palette.off }
    }
    private func verb(_ k: NetEvent.Kind) -> String {
        switch k { case .opened: "connected to"; case .closed: "closed"; case .listening: "started listening on"; case .stopped: "stopped listening on" }
    }
}
