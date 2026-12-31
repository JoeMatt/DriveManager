import DriveLink
import SwiftUI

// The LAN part of the Network tab: this Mac's reading and each paired Mac's, put together by
// the network they share. A paired Mac sends its reading over the same encrypted DriveLink
// channel as its drives, and only a paired Mac is ever answered. Read-only.

/// What one Mac sends a paired Mac about its network.
struct RemoteNetwork: Codable {
    var snapshot: NetworkSnapshot
    /// Optional so that a later version can leave it out.
    var activity: NetActivity?
    /// True when this Mac has the helper and lets paired Macs ask for changes. Nil from a
    /// version that cannot change settings.
    var changes: Bool? = nil
}

struct LanMachine: Identifiable {
    var id: String                 // "local", or the paired Mac's id
    var name: String
    var snapshot: NetworkSnapshot?
    var activity: NetActivity?
    /// Why there is no reading, when there is none.
    var status: String?
    /// Whether this Mac lets paired Macs change its network settings. Nil when it cannot say.
    var changes: Bool? = nil
}

struct LanMember: Identifiable {
    var machine: String
    var machineName: String
    var interface: NetInterface
    var address: String
    var id: String { machine + "/" + interface.id }
}

struct LanNetwork: Identifiable {
    var subnet: String
    var router: String?
    var members: [LanMember] = []
    var id: String { subnet + "|" + (router ?? "") }
}

enum LanMap {
    /// Networks with the Macs on them. Two Macs are on one network when their links have the
    /// same subnet and do not name different routers (two sites can use the same numbers).
    static func networks(_ machines: [LanMachine]) -> [LanNetwork] {
        var out: [LanNetwork] = []
        for m in machines {
            for link in m.snapshot?.links ?? [] {
                guard let address = link.v4.first(where: { $0.subnet != nil && !$0.linkLocal }), let subnet = address.subnet else { continue }
                let member = LanMember(machine: m.id, machineName: m.name, interface: link, address: address.ip)
                if let i = out.firstIndex(where: { $0.subnet == subnet && ($0.router == nil || link.router == nil || $0.router == link.router) }) {
                    out[i].members.append(member)
                    if out[i].router == nil { out[i].router = link.router }
                } else {
                    out.append(LanNetwork(subnet: subnet, router: link.router, members: [member]))
                }
            }
        }
        return out.sorted { ($1.members.count, $0.subnet) < ($0.members.count, $1.subnet) }
    }

    /// What stands out when the Macs are looked at together.
    static func findings(_ machines: [LanMachine]) -> [NetFinding] {
        var out: [NetFinding] = []
        for n in networks(machines) {
            for (address, group) in Dictionary(grouping: n.members, by: \.address).sorted(by: { $0.key < $1.key }) where Set(group.map(\.machine)).count > 1 {
                out.append(NetFinding(id: "duplicate:" + address, title: "\(group.map(\.machineName).joined(separator: " and ")) use the same address",
                                      detail: "Both report \(address) on \(n.subnet). Two machines with one address knock each other off the network. Give one a different address, or let the router assign both.", serious: true))
            }
            for (machine, group) in Dictionary(grouping: n.members, by: \.machine).sorted(by: { $0.key < $1.key }) where group.count > 1 {
                out.append(NetFinding(id: "twice:" + machine + ":" + n.subnet, title: "\(group[0].machineName) is on \(n.subnet) twice",
                                      detail: "Through \(group.map { "\($0.interface.name) (\($0.address))" }.joined(separator: " and ")). Other machines can reach it at either address, and macOS can rename it to \"name-2\" because it announces its name on both.",
                                      interfaces: group.map(\.id)))
            }
        }
        for m in machines where m.snapshot?.firewall.on == false {
            out.append(NetFinding(id: "firewall-off:" + m.id, title: "The firewall is off on \(m.name)",
                                  detail: "Any app there that listens for connections can be reached from every network it is on.", serious: true))
        }
        return out
    }
}

extension Store {
    /// Answers a paired Mac that asks for this Mac's network. Reads it fresh, off the main thread.
    func remoteNetwork() async -> RemoteNetwork {
        await Task.detached(priority: .utility) {
            let helper = NetHelperClient().status
            return RemoteNetwork(snapshot: NetworkScanner.scan(), activity: NetworkActivityScanner.sample(),
                                 changes: helper.map { $0.version == NetHelper.version && $0.remoteAllowed } ?? false)
        }.value
    }
}

@MainActor
final class NetworkLanStore: ObservableObject {
    static let shared = NetworkLanStore()
    @Published var readings: [String: RemoteNetwork] = [:]
    @Published var problems: [String: String] = [:]
    private var asking = false

    /// Asks every connected paired Mac for its network.
    func refresh(_ store: Store) {
        guard !asking, let request = store.remoteRequest else { return }
        asking = true
        let groups = store.remote
        Task {
            for g in groups {
                guard g.status == nil else { readings[g.id] = nil; problems[g.id] = g.status?.isEmpty == false ? g.status : "Not connected."; continue }
                do {
                    let answer = try await request(g.id, "network", try LinkBody.encode(LinkEmpty()))
                    readings[g.id] = try LinkBody.decode(RemoteNetwork.self, from: answer)
                    problems[g.id] = nil
                } catch {
                    readings[g.id] = nil
                    problems[g.id] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
            for id in readings.keys where !groups.contains(where: { $0.id == id }) { readings[id] = nil; problems[id] = nil }
            asking = false
        }
    }

    func machines(_ store: Store, local: NetworkSnapshot?, activity: NetActivity?) -> [LanMachine] {
        [LanMachine(id: "local", name: local?.hostName ?? "This Mac", snapshot: local, activity: activity)]
            + store.remote.map { LanMachine(id: $0.id, name: $0.name, snapshot: readings[$0.id]?.snapshot, activity: readings[$0.id]?.activity, status: problems[$0.id], changes: readings[$0.id]?.changes) }
    }
}

private func rounded(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .rounded) }

struct NetworkLanView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var net = NetworkStore.shared
    @ObservedObject private var activity = NetworkActivityStore.shared
    @ObservedObject private var lan = NetworkLanStore.shared
    @State private var changing: RemoteGroup?

    var body: some View {
        ZoomScroll("network.lan", [.horizontal, .vertical]) {
            NetworkLanMap(machines: lan.machines(store, local: net.snapshot, activity: activity.activity)) { machine in
                changing = store.remote.first { $0.id == machine.id }
            }
        }
        .sheet(item: $changing) { machine in RemoteNetworkChangeSheet(machine: machine) { changing = nil } }
        .task {
            while !Task.isCancelled {
                lan.refresh(store)
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }
}

/// The picture itself, with no scrolling, so it can also be drawn to an image.
struct NetworkLanMap: View {
    var machines: [LanMachine]
    /// Opens the sheet that changes a paired Mac's settings. Nil in a picture.
    var change: ((LanMachine) -> Void)? = nil

    var body: some View {
        let networks = LanMap.networks(machines)
        let findings = LanMap.findings(machines)
        let flagged = Set(findings.flatMap(\.interfaces))
        VStack(alignment: .leading, spacing: 22) {
            ForEach(findings) { f in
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
            ForEach(networks) { n in
                HStack(alignment: .center, spacing: 0) {
                    LanCard(symbol: "network", tint: Palette.gray, title: "Network", value: n.subnet,
                            caption: [n.router.map { "router \($0)" }, "\(Set(n.members.map(\.machine)).count) Mac\(Set(n.members.map(\.machine)).count == 1 ? "" : "s")"].compactMap { $0 }.joined(separator: " · "))
                        .frame(width: 260)
                    Rectangle().fill(Palette.line).frame(width: 26, height: 3)
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(n.members) { m in
                            let tint = m.interface.kind == .wifi ? Palette.blue : Palette.ok
                            HStack(spacing: 0) {
                                Rectangle().fill(tint).frame(width: 30, height: 3)
                                LanCard(symbol: m.interface.kind.symbol, tint: tint, title: m.machineName, value: m.address,
                                        caption: [m.interface.name, m.interface.id, fmtLink(m.interface.linkBps)].compactMap { $0 }.joined(separator: " · "),
                                        badge: m.machine == "local" ? "THIS MAC" : nil, flagged: flagged.contains(m.id))
                                    .frame(width: 300)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    .overlay(alignment: .leading) { Rectangle().fill(Palette.line).frame(width: 3) }
                }
            }
            if networks.isEmpty { Text("No Mac reports a network yet.").font(rounded(15, .semibold)).foregroundStyle(Palette.dim) }
            Text("MACS").font(rounded(11, .bold)).kerning(1).foregroundStyle(Palette.dim)
            ForEach(machines) { m in machine(m) }
            if machines.count < 2 {
                Text("Pair another Mac in Settings, Other Macs, and its network joins this map. Both Macs need this version of Drive Manager.")
                    .font(rounded(12)).foregroundStyle(Palette.dim)
            }
        }
        .padding(28)
    }

    private func machine(_ m: LanMachine) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "desktopcomputer").font(.system(size: 15, weight: .semibold)).foregroundStyle(.black)
                    .frame(width: 34, height: 34).background(Palette.purple, in: Circle())
                Text(m.name).font(rounded(17, .bold))
                if m.id == "local" { Text("THIS MAC").font(rounded(9, .heavy)).padding(.horizontal, 6).padding(.vertical, 2).background(Palette.purple.opacity(0.25), in: Capsule()).foregroundStyle(Palette.purple) }
                Spacer(minLength: 0)
            }
            if m.snapshot != nil {
                let ports: String = m.openPortsLine
                Text(m.summaryLine).font(rounded(12)).foregroundStyle(Palette.dim)
                if !ports.isEmpty {
                    Text(ports).font(rounded(12, .medium)).foregroundStyle(Palette.warn).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(m.status ?? "Reading…").font(rounded(12)).foregroundStyle(Palette.warn)
            }
            if let change, m.id != "local", m.snapshot != nil {
                if m.changes == true {
                    Button("Change settings…") { change(m) }
                } else {
                    Text(m.changes == nil ? "Its version of Drive Manager cannot change network settings."
                         : "It does not let paired Macs change its network settings. That is switched on at that Mac: Network, Map, click the Mac.")
                        .font(rounded(11)).foregroundStyle(Palette.off).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14).frame(maxWidth: 760, alignment: .leading)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Palette.purple.opacity(0.35)))
    }
}

private struct LanCard: View {
    var symbol: String
    var tint: Color
    var title: String
    var value: String
    var caption: String
    var badge: String? = nil
    var flagged = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(.black)
                .frame(width: 38, height: 38).background(tint, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(title.uppercased()).font(rounded(11, .bold)).kerning(0.8).foregroundStyle(tint).lineLimit(1)
                    if let badge { Text(badge).font(rounded(9, .heavy)).padding(.horizontal, 6).padding(.vertical, 2).background(tint.opacity(0.25), in: Capsule()).foregroundStyle(tint) }
                    if flagged { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Palette.warn) }
                }
                Text(value).font(rounded(20, .bold)).lineLimit(1).truncationMode(.middle)
                if !caption.isEmpty { Text(caption).font(rounded(11)).foregroundStyle(Palette.dim).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(tint.opacity(0.4)))
    }
}

extension LanMachine {
    /// Programs on this Mac with a port other computers can reach.
    var reachableApps: [NetApp] {
        let all: [NetApp] = activity?.apps ?? []
        return all.filter { !$0.openPorts.isEmpty }
    }

    /// One line about this Mac: firewall, links, tunnels, VPN and reachable ports.
    /// Built step by step, because older compilers give up on it as one expression.
    var summaryLine: String {
        guard let s = snapshot else { return "" }
        var parts: [String] = []
        parts.append("Firewall " + s.firewall.summary.lowercased())
        let links: Int = s.links.count
        parts.append("\(links) connected link" + (links == 1 ? "" : "s"))
        let tunnels: [String] = s.tunnels.map { $0.owner ?? $0.id }
        if !tunnels.isEmpty { parts.append("tunnels: " + tunnels.joined(separator: ", ")) }
        let vpns: [String] = s.vpns.filter(\.connected).map(\.name)
        if !vpns.isEmpty { parts.append("VPN: " + vpns.joined(separator: ", ")) }
        if activity != nil {
            let ports: Set<NetPort> = Set(reachableApps.flatMap(\.openPorts))
            parts.append("ports others can reach: \(ports.count)")
        }
        return parts.joined(separator: " · ")
    }

    /// The first programs with reachable ports, each with up to three of them.
    var openPortsLine: String {
        var parts: [String] = []
        for app in reachableApps.prefix(14) {
            let labels: [String] = app.openPorts.prefix(3).map(\.label)
            parts.append(app.name + " " + labels.joined(separator: ", "))
        }
        return parts.joined(separator: "   ·   ")
    }

    /// Two made-up Macs on one made-up network, for screenshots and tests.
    static let sample: [LanMachine] = {
        var book = NetworkSnapshot(hostName: "laptop")
        book.interfaces = [NetInterface(id: "en0", name: "Wi-Fi", kind: .wifi, up: true, active: true, mtu: 1500, addresses: [NetAddress(ip: "192.0.2.44", prefix: 24)],
                                        order: 1, method: "DHCP", router: "192.0.2.1", primary: true, dns: ["192.0.2.1"])]
        book.firewall = NetFirewall(on: true, stealth: true, blockAll: false)
        let bookApps = NetActivity(processes: [NetProcess(pid: 77, name: "Drive Manager", sockets: [NetSocket(proto: "tcp", local: "*", localPort: 49410, state: "Listen")])])
        return [LanMachine(id: "local", name: "office-mac", snapshot: .sample, activity: .sample),
                LanMachine(id: "LAPTOP", name: "laptop", snapshot: book, activity: bookApps),
                LanMachine(id: "OLD", name: "old-mini", status: "Drive Manager on the other Mac does not know this request. Update it.")]
    }()
}
