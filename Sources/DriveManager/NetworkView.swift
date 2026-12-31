import SwiftUI

// The Network tab: this Mac, its firewall, each connected interface and the network behind it,
// drawn left to right the way Wiring draws drives. Reading is all it does itself; changing a
// setting goes through NetworkChangeView.swift and the helper.

@MainActor
final class NetworkStore: ObservableObject {
    static let shared = NetworkStore()
    @Published var snapshot: NetworkSnapshot?
    private var scanning = false

    func refresh() {
        guard !scanning else { return }
        scanning = true
        Task.detached(priority: .utility) {
            let found = NetworkScanner.scan()
            await MainActor.run {
                self.scanning = false
                // Publish only a change, so the view is not redrawn every few seconds for nothing.
                var same = found
                same.scannedAt = self.snapshot?.scannedAt ?? found.scannedAt
                if same != self.snapshot { self.snapshot = found }
            }
        }
    }
}

private func rounded(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .rounded) }

private extension NetInterface {
    var tint: Color {
        switch kind {
        case .ethernet, .thunderbolt, .bridge: Palette.ok
        case .wifi: Palette.blue
        case .tunnel: Palette.purple
        default: Palette.gray
        }
    }
    /// The one address to show large: IPv4 first, then any routable address.
    var headline: String {
        (routable.first { !$0.v6 } ?? routable.first ?? v4.first { !$0.loopback } ?? addresses.first { !$0.loopback })?.ip ?? "no address"
    }
    var caption: String {
        [id, fmtLink(linkBps), method, mtu.map { $0 == 1500 ? nil : "MTU \($0)" } ?? nil].compactMap { $0 }.joined(separator: " · ")
    }
}

enum NetworkPart: String, CaseIterable, Identifiable { case map = "Map", apps = "Apps", log = "Log", lan = "LAN"; var id: String { rawValue } }

struct NetworkView: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var net = NetworkStore.shared
    @AppStorage("network.part") private var part = NetworkPart.map
    @ObservedObject private var changes = NetworkChangeStore.shared
    @State private var selection: String?
    @State private var changing: NetChangeTarget?

    var body: some View {
        VStack(spacing: 0) {
            Picker("Part", selection: $part) { ForEach(NetworkPart.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize().padding(.vertical, 8)
            NetworkChangeBar()
            switch part {
            case .map: map
            case .apps: NetworkAppsView()
            case .log: NetworkLogView()
            case .lan: NetworkLanView()
            }
        }
        .task {
            // The map changes rarely; sockets change all the time. Both stop when the tab closes.
            var tick = 0
            changes.drives = store
            changes.loadSettings()
            while !Task.isCancelled {
                if tick % 3 == 0 { net.refresh(); changes.refresh() }
                NetworkActivityStore.shared.sample()
                tick += 1
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private var map: some View {
        HStack(spacing: 0) {
            if let snapshot = net.snapshot {
                ZoomScroll("network", [.horizontal, .vertical]) {
                    NetworkGraph(snapshot: snapshot, selection: $selection)
                }
                if let selection {
                    Divider()
                    NetworkDetail(snapshot: snapshot, selection: selection, change: { target in
                        changes.settings = nil
                        changes.loadSettings()
                        changing = target
                    }) { self.selection = nil }.frame(width: 340)
                }
            } else {
                ProgressView("Reading the network…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(item: $changing) { target in
            if let settings = changes.settings, let snapshot = net.snapshot {
                NetworkChangeSheet(target: target, snapshot: snapshot, settings: settings) { changing = nil }
            } else {
                ProgressView("Reading the settings…").padding(40)
            }
        }
    }
}

/// The picture itself, with no scrolling, so it can also be drawn to an image.
struct NetworkGraph: View {
    var snapshot: NetworkSnapshot
    @Binding var selection: String?

    /// Connected interfaces grouped by the network they are on, so two links to one network meet at one card.
    private var groups: [(key: String, links: [NetInterface])] {
        var out: [(key: String, links: [NetInterface])] = []
        for link in snapshot.links {
            let key = link.subnets.first ?? "link:" + link.id
            if let i = out.firstIndex(where: { $0.key == key }) { out[i].links.append(link) } else { out.append((key, [link])) }
        }
        return out
    }

    var body: some View {
        let flagged = Set(snapshot.findings.flatMap(\.interfaces))
        VStack(alignment: .leading, spacing: 22) {
            ForEach(snapshot.findings) { f in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 18)).foregroundStyle(f.serious ? Palette.bad : Palette.warn)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(f.title).font(rounded(15, .semibold))
                        Text(f.detail).font(rounded(12)).foregroundStyle(Palette.dim).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14).frame(maxWidth: 760, alignment: .leading)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke((f.serious ? Palette.bad : Palette.warn).opacity(0.5)))
            }
            HStack(alignment: .center, spacing: 0) {
                NetCard(symbol: "macstudio", tint: Palette.purple, title: "This Mac", value: snapshot.hostName,
                        caption: "\(snapshot.links.count) connected · \(snapshot.routes.count) routes", selected: selection == "mac")
                    .frame(width: 210).onTapGesture { selection = "mac" }
                Wire(color: Palette.line, width: 26)
                let wall = snapshot.firewall
                NetCard(symbol: wall.on == true ? "shield.lefthalf.filled" : "shield.slash", tint: wall.on == true ? Palette.ok : wall.on == false ? Palette.bad : Palette.gray,
                        title: "Firewall", value: wall.summary,
                        caption: wall.filters.isEmpty ? "built into macOS" : "+ " + wall.filters.map(\.name).joined(separator: ", "), selected: selection == "firewall")
                    .frame(width: 210).onTapGesture { selection = "firewall" }
                Wire(color: Palette.line, width: 26)
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(groups, id: \.key) { group in
                        HStack(alignment: .center, spacing: 0) {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(group.links) { link in
                                    HStack(spacing: 0) {
                                        Wire(color: link.tint, width: 30)
                                        interfaceCard(link, flagged: flagged.contains(link.id))
                                        Wire(color: link.tint, width: 30)
                                    }
                                }
                            }
                            .overlay(alignment: .trailing) { if group.links.count > 1 { Rectangle().fill(Palette.warn).frame(width: 3).padding(.vertical, 44) } }
                            let first = group.links[0]
                            let alone = first.routable.isEmpty ? "reaches only what is on the same cable" : nil
                            Wire(color: group.links.count > 1 ? Palette.warn : first.tint, width: 26)
                            NetCard(symbol: "network", tint: group.links.count > 1 ? Palette.warn : Palette.gray, title: "Network",
                                    value: first.routable.isEmpty ? "Self-assigned" : first.subnets.first ?? "IPv6 only",
                                    caption: [first.router.map { "router \($0)" }, first.dns.isEmpty || first.dns == [first.router ?? ""] ? nil : "DNS " + first.dns[0], alone].compactMap { $0 }.joined(separator: " · "),
                                    selected: false)
                                .frame(width: 300)
                        }
                    }
                    ForEach(snapshot.tunnels) { tunnel in
                        HStack(spacing: 0) {
                            Wire(color: tunnel.tint, width: 30)
                            interfaceCard(tunnel, flagged: flagged.contains(tunnel.id))
                            Wire(color: tunnel.tint, width: 30)
                            Text(tunnel.primary ? "carries everything without a closer route" : "leaves through \(snapshot.primary?.name ?? "the default route")")
                                .font(rounded(12)).foregroundStyle(Palette.dim)
                        }
                    }
                    if groups.isEmpty && snapshot.tunnels.isEmpty {
                        Text("Not connected to any network").font(rounded(15, .semibold)).foregroundStyle(Palette.dim).padding(.leading, 30)
                    }
                }
                .padding(.vertical, 6)
                .overlay(alignment: .leading) { Rectangle().fill(Palette.line).frame(width: 3) }
            }
            footer
        }
        .padding(28)
    }

    private func interfaceCard(_ i: NetInterface, flagged: Bool) -> some View {
        NetCard(symbol: i.kind.symbol, tint: i.tint,
                title: i.kind == .tunnel ? (i.owner ?? "Tunnel") : i.name,
                value: i.headline, caption: i.caption,
                badge: i.primary ? "PRIMARY" : nil, flagged: flagged, selected: selection == i.id)
            .frame(width: 280).onTapGesture { selection = i.id }
    }

    @ViewBuilder private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !snapshot.vpns.isEmpty {
                chips("VPNS", snapshot.vpns.map { ($0.id, "\($0.name) · \($0.type) · \($0.state)", $0.connected ? Palette.purple : Palette.off) }, select: false)
            }
            if !snapshot.idle.isEmpty {
                chips("NOT CONNECTED", snapshot.idle.map { ($0.id, $0.name + ($0.serviceOff ? " (off)" : ""), Palette.off) }, select: true)
            }
            if !snapshot.systemTunnels.isEmpty {
                let owners = Dictionary(grouping: snapshot.systemTunnels) { $0.owner ?? "held by the system" }.map { "\($0.value.count) × \($0.key)" }.sorted()
                Text("\(snapshot.systemTunnels.count) more tunnels have only link-local addresses (\(owners.joined(separator: ", "))). That is how the ones macOS keeps for iCloud and Continuity look.")
                    .font(rounded(12)).foregroundStyle(Palette.dim)
            }
        }
    }

    private func chips(_ title: String, _ items: [(id: String, text: String, color: Color)], select: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title).font(rounded(11, .bold)).kerning(1).foregroundStyle(Palette.dim).frame(width: 120, alignment: .leading)
            ForEach(items, id: \.id) { item in
                Text(item.text).font(rounded(12, .medium))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.black, in: Capsule())
                    .overlay(Capsule().stroke(selection == item.id ? Color.white : item.color.opacity(0.7)))
                    .onTapGesture { if select { selection = item.id } }
            }
        }
    }
}

private struct Wire: View {
    var color: Color
    var width: CGFloat
    var body: some View { Rectangle().fill(color).frame(width: width, height: 3) }
}

/// One node of the map: a round glyph, a small title, one large value and a caption, on black.
private struct NetCard: View {
    var symbol: String
    var tint: Color
    var title: String
    var value: String
    var caption: String
    var badge: String? = nil
    var flagged = false
    var selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(.black)
                .frame(width: 38, height: 38).background(tint, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(title.uppercased()).font(rounded(11, .bold)).kerning(0.8).foregroundStyle(tint).lineLimit(1)
                    if let badge {
                        Text(badge).font(rounded(9, .heavy)).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(tint.opacity(0.25), in: Capsule()).foregroundStyle(tint)
                    }
                    if flagged { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Palette.warn) }
                }
                Text(value).font(rounded(20, .bold)).lineLimit(1).truncationMode(.middle)
                if !caption.isEmpty { Text(caption).font(rounded(11)).foregroundStyle(Palette.dim).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(selected ? Color.white : tint.opacity(0.4), lineWidth: selected ? 2 : 1))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// The settings of whatever is selected in the map.
struct NetworkDetail: View {
    var snapshot: NetworkSnapshot
    var selection: String
    /// Opens the sheet that changes a setting. Nil where nothing can be changed.
    var change: ((NetChangeTarget) -> Void)? = nil
    var close: () -> Void
    @ObservedObject private var changes = NetworkChangeStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(title).font(rounded(20, .bold))
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(Palette.dim)
                }
                if selection == "mac" { mac } else if selection == "firewall" { firewall } else if let i = snapshot.interface(selection) { interface(i) }
                Text("Read from macOS \(snapshot.scannedAt.formatted(date: .omitted, time: .standard)). " + (change == nil ? "Nothing here changes a setting." : "A change is shown in full before it is made, and undone unless you keep it."))
                    .font(rounded(11)).foregroundStyle(Palette.off)
            }.padding(16)
        }
        .background(Palette.panel)
    }

    private var title: String {
        selection == "mac" ? snapshot.hostName : selection == "firewall" ? "Firewall" : snapshot.interface(selection).map { $0.kind == .tunnel ? ($0.owner ?? $0.id) : $0.name } ?? selection
    }

    @ViewBuilder private func interface(_ i: NetInterface) -> some View {
        if let change, i.order != nil { Button("Change settings…") { change(.service(device: i.id)) } }
        section("INTERFACE") {
            row("Device", i.id)
            row("Type", i.kind.label)
            row("State", i.connected ? (i.primary ? "Connected, primary" : "Connected") : i.serviceOff ? "Turned off" : i.active == false ? "Nothing plugged in" : "Not connected")
            if let o = i.order { row("Service order", "\(o)") }
            if let m = i.method { row("Configured", m) }
            if let l = fmtLink(i.linkBps) { row("Link", l + (i.media.map { " (\($0))" } ?? "")) }
            if let m = i.mtu { row("MTU", "\(m)") }
            if let m = i.mac { row("MAC", m) }
            if !i.members.isEmpty { row("Members", i.members.joined(separator: ", ")) }
        }
        if i.kind == .tunnel {
            section("HELD OPEN BY") {
                row("Program", i.owner ?? "a system service or another user")
                if let p = i.ownerPID { row("Process", "\(p)") }
                row("Part of macOS", i.ownerIsSystem.map { $0 ? "yes" : "no" } ?? "not known")
            }
        }
        section("ADDRESSES") {
            if i.addresses.isEmpty { Text("none").font(rounded(12)).foregroundStyle(Palette.dim) }
            ForEach(i.addresses, id: \.self) { a in
                row(a.v6 ? "IPv6" : "IPv4", "\(a.ip)/\(a.prefix)" + (a.peer.map { " → \($0)" } ?? "") + (a.linkLocal ? "  (link-local)" : ""))
            }
            if let r = i.router { row("Router", r) }
            if !i.dns.isEmpty { row("DNS", i.dns.joined(separator: "\n")) }
        }
        if i.rxBytes != nil || i.txBytes != nil {
            section("SINCE THE MAC STARTED") {
                row("Received", fmtCount(i.rxBytes) ?? "—")
                row("Sent", fmtCount(i.txBytes) ?? "—")
            }
        }
        let routes = snapshot.routes.filter { $0.interface == i.id }
        if !routes.isEmpty { section("ROUTES THROUGH IT") { routeRows(routes) } }
    }

    @ViewBuilder private var firewall: some View {
        let f = snapshot.firewall
        if let change { Button("Change…") { change(.firewall) } }
        section("MACOS APPLICATION FIREWALL") {
            row("State", f.on.map { $0 ? "On" : "Off" } ?? "not readable")
            row("Stealth mode", f.stealth.map { $0 ? "On" : "Off" } ?? "not readable")
            row("Block all incoming", f.blockAll.map { $0 ? "On" : "Off" } ?? "not readable")
            Text("It decides per app whether incoming connections are let in, on every interface alike.")
                .font(rounded(11)).foregroundStyle(Palette.dim).fixedSize(horizontal: false, vertical: true)
        }
        section("NETWORK EXTENSIONS") {
            if f.filters.isEmpty { Text("None installed.").font(rounded(12)).foregroundStyle(Palette.dim) }
            ForEach(f.filters) { row($0.name, $0.active ? "active" : "not active") }
        }
        section("PACKET FILTER (PF)") {
            Text("Only an administrator can read the packet filter's rules, so Drive Manager does not show them.")
                .font(rounded(11)).foregroundStyle(Palette.dim).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var mac: some View {
        if change != nil, changes.helperReady {
            section("PAIRED MACS") {
                Toggle("May change this Mac's network settings", isOn: Binding(get: { changes.status?.remoteAllowed ?? false }, set: { changes.allowRemote($0) }))
                    .font(rounded(12)).disabled(changes.busy)
                Text("Off unless you switch it on here, with an administrator's approval. While it is on, a paired Mac's changes need no approval at this Mac. They are still undone unless that Mac keeps them.")
                    .font(rounded(11)).foregroundStyle(Palette.dim).fixedSize(horizontal: false, vertical: true)
            }
        }
        if change != nil, let last = changes.status?.last, changes.status?.pending == nil {
            section("LAST KEPT CHANGE") {
                Text(last.title).font(rounded(12)).fixedSize(horizontal: false, vertical: true)
                Button("Undo it…") {
                    changes.undoLast(context: .local(snapshot: snapshot, settings: changes.settings ?? NetSettings()))
                }.disabled(changes.busy)
            }
        }
        section("SERVICE ORDER") {
            ForEach(snapshot.interfaces.filter { $0.order != nil }.sorted { ($0.order ?? 0) < ($1.order ?? 0) }) { i in
                row("\(i.order ?? 0). \(i.name)", i.connected ? i.headline : i.serviceOff ? "off" : "not connected")
            }
        }
        if !snapshot.vpns.isEmpty { section("VPNS") { ForEach(snapshot.vpns) { row($0.name, "\($0.type) · \($0.state)") } } }
        section("ROUTES") { routeRows(snapshot.routes) }
    }

    private func routeRows(_ routes: [NetRoute]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(routes.prefix(60)) { r in
                HStack(alignment: .top, spacing: 6) {
                    Text(r.destination).frame(width: 118, alignment: .leading)
                    Text("→ " + r.gateway).foregroundStyle(Palette.dim).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(r.interface + (r.scoped ? " only" : "")).foregroundStyle(r.isDefault && !r.scoped ? Palette.ok : Palette.dim)
                }.font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
            }
            if routes.count > 60 { Text("and \(routes.count - 60) more").font(rounded(11)).foregroundStyle(Palette.dim) }
        }
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(rounded(11, .bold)).kerning(1).foregroundStyle(Palette.dim)
            content()
        }
    }
    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) {
            Text(k).font(rounded(12)).foregroundStyle(Palette.dim).frame(width: 110, alignment: .leading)
            Text(v).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
