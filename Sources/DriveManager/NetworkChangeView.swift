import AppKit
import SwiftUI

// The Network tab's controls for changing settings: a sheet that shows exactly what will run
// before anything does, and a bar that counts down until the change is kept or undone.

private func rounded(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .rounded) }

/// What the sheet edits for one network service, as text fields hold it.
struct NetServiceDraft: Equatable {
    var enabled = true
    var manual = false
    var ip = ""
    var mask = ""
    var router = ""
    var dns = ""
    var search = ""
    var first = false

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" || $0 == ";" }).map(String.init)
    }

    /// The draft that changes nothing. A service on DHCP gets its present address filled in,
    /// so switching to a manual address starts from what works now.
    init(service name: String, settings: NetSettings, interface: NetInterface? = nil) {
        let s = settings.services[name] ?? NetServiceSettings()
        enabled = s.enabled
        manual = s.method == "manual"
        ip = s.ip
        mask = s.mask
        router = s.router
        if !manual, let address = interface?.v4.first(where: { !$0.linkLocal && !$0.loopback }) {
            ip = address.ip
            mask = IPv4.text(IPv4.mask(address.prefix))
            router = interface?.router ?? ""
        }
        dns = s.dns.joined(separator: ", ")
        search = s.searchDomains.joined(separator: ", ")
        first = settings.order.first == name
    }

    /// The changes that turn the settings into this draft. Turning the service off goes last
    /// and turning it on goes first, so the other changes land on a service that is on.
    func changes(service name: String, settings: NetSettings) -> [NetChange] {
        guard let s = settings.services[name] else { return [] }
        var out: [NetChange] = []
        if enabled && !s.enabled { out.append(.serviceEnabled(service: name, on: true)) }
        if manual {
            if s.method != "manual" || s.ip != ip || s.mask != mask || s.router != router {
                out.append(.manual(service: name, ip: ip.trimmingCharacters(in: .whitespaces), mask: mask.trimmingCharacters(in: .whitespaces), router: router.trimmingCharacters(in: .whitespaces)))
            }
        } else if s.method == "manual" {
            out.append(.dhcp(service: name))
        }
        if Self.words(dns) != s.dns { out.append(.dns(service: name, servers: Self.words(dns))) }
        if Self.words(search) != s.searchDomains { out.append(.searchDomains(service: name, domains: Self.words(search))) }
        if first && settings.order.first != name { out.append(.serviceOrder([name] + settings.order.filter { $0 != name })) }
        if !enabled && s.enabled { out.append(.serviceEnabled(service: name, on: false)) }
        return out
    }
}

@MainActor
final class NetworkChangeStore: ObservableObject {
    static let shared = NetworkChangeStore()
    /// What the helper says. Nil when it is not installed or not answering.
    @Published var status: NetChangeStatus?
    @Published var asked = false
    /// This Mac's settings as they are, for the sheet to start from.
    @Published var settings: NetSettings?
    @Published var problems: [String] = []
    @Published var busy = false
    private var watching = false
    /// Changes waiting on paired Macs, by the Mac's id, and the Macs that stopped answering.
    @Published var remote: [String: NetChangeStatus] = [:]
    @Published var remoteLost: Set<String> = []
    /// The drives' store, which holds the connections to paired Macs. Set by the Network tab.
    weak var drives: Store?

    var helperReady: Bool { status?.version == NetHelper.version }
    /// Nothing for the bar to show.
    var quiet: Bool { status?.pending == nil && remote.values.allSatisfy { $0.pending == nil } && problems.isEmpty }

    func refresh() {
        Task {
            let found = await Task.detached { NetHelperClient().status }.value
            asked = true
            if found != status { status = found }
            if found?.pending != nil { watch() }
        }
    }

    /// While a change waits, ask the helper every second so the countdown is the helper's own.
    private func watch() {
        guard !watching else { return }
        watching = true
        Task {
            while status?.pending != nil {
                try? await Task.sleep(for: .seconds(1))
                let found = await Task.detached { NetHelperClient().status }.value
                if found != status { status = found }
            }
            watching = false
            NetworkStore.shared.refresh()
        }
    }

    func loadSettings() {
        Task { settings = await Task.detached { SystemNetSettings().read() }.value }
    }

    private func send(_ request: NetHelperRequest, approval: Bool) {
        guard !busy else { return }
        busy = true
        problems = []
        Task {
            let reply: NetHelperReply? = await Task.detached {
                var request = request
                // Held until the helper has answered, then let go.
                var token: NetAuthorization.Token?
                if approval {
                    token = NetAuthorization.ask()
                    guard token != nil else { return NetHelperReply(ok: false, problems: ["An administrator did not approve, so nothing was changed."]) }
                    request.auth = token?.form
                }
                let reply = NetHelperClient().send(request)
                token = nil
                return reply
            }.value
            busy = false
            guard let reply else { status = nil; problems = ["The network helper did not answer."]; return }
            status = reply.status
            problems = reply.problems
            if reply.status.pending != nil { watch() }
            NetworkStore.shared.refresh()
            loadSettings()
        }
    }

    func apply(_ changes: [NetChange], context: NetChangeContext) { send(NetHelperRequest(op: "apply", changes: changes, context: context), approval: true) }
    func keep() { if let id = status?.pending?.id { send(NetHelperRequest(op: "confirm", id: id), approval: false) } }
    func undoNow() { send(NetHelperRequest(op: "revert"), approval: false) }
    func undoLast(context: NetChangeContext) { send(NetHelperRequest(op: "undo", context: context), approval: true) }

    func installHelper() {
        Task {
            _ = await Task.detached { NetHelper.askAdministrator() }.value
            try? await Task.sleep(for: .seconds(1))
            refresh()
        }
    }

    /// Addresses the other Macs hold, so a manual address that clashes is refused. `except` is
    /// the paired Mac being changed, and `local` this Mac's own reading when it is one of the others.
    func taken(except: String? = nil, local: NetworkSnapshot? = nil) -> [String: String] {
        var out: [String: String] = [:]
        let others = NetworkLanStore.shared.readings.filter { $0.key != except }.map(\.value.snapshot) + (local.map { [$0] } ?? [])
        for snapshot in others {
            for link in snapshot.links { for a in link.v4 where !a.linkLocal { out[a.ip] = snapshot.hostName } }
        }
        return out
    }
}

/// The bars across the Network tab while a change waits, here or on a paired Mac, and after
/// one was refused.
struct NetworkChangeBar: View {
    @ObservedObject private var changes = NetworkChangeStore.shared

    var body: some View {
        VStack(spacing: 8) {
            if let status = changes.status, let pending = status.pending {
                waiting(pending, remaining: status.remaining, where: nil, lost: false,
                        keep: { changes.keep() }, undo: { changes.undoNow() })
            }
            ForEach(changes.remote.keys.sorted(), id: \.self) { machine in
                if let status = changes.remote[machine], let pending = status.pending {
                    waiting(pending, remaining: status.remaining, where: changes.drives?.remote.first { $0.id == machine }?.name ?? "the other Mac",
                            lost: changes.remoteLost.contains(machine),
                            keep: { changes.remoteKeep(machine) }, undo: { changes.remoteUndo(machine) })
                }
            }
            if !changes.problems.isEmpty { refused }
        }
        .padding(.horizontal, 16).padding(.bottom, changes.quiet ? 0 : 8)
    }

    private func waiting(_ pending: NetPending, remaining: Int, where place: String?, lost: Bool, keep: @escaping () -> Void, undo: @escaping () -> Void) -> some View {
        let stuck: Bool = pending.failedReverts > 0
        let tint: Color = stuck ? Palette.bad : Palette.warn
        let on: String = place.map { " on \($0)" } ?? ""
        let headline: String = stuck ? "Putting the old settings back\(on) failed. The helper keeps trying."
            : lost ? "Lost contact with \(place ?? "the other Mac"). It puts the old settings back when its countdown ends."
            : "Changed\(on). The old settings come back unless you keep this."
        return HStack(spacing: 12) {
            Text(stuck ? "!" : "\(remaining)")
                .font(rounded(20, .bold)).monospacedDigit().foregroundStyle(.black)
                .frame(width: 46, height: 46).background(tint, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(rounded(14, .semibold))
                Text(pending.title).font(rounded(12)).foregroundStyle(Palette.dim).lineLimit(2)
            }
            Spacer(minLength: 0)
            if !stuck {
                Button("Undo now", action: undo)
                Button("Keep this change", action: keep).buttonStyle(.borderedProminent).tint(Palette.ok)
            }
        }
        .disabled(changes.busy)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(tint.opacity(0.6)))
    }

    private var refused: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.bad)
            Text(changes.problems.joined(separator: "\n")).font(rounded(12)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button { changes.problems = [] } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(Palette.dim)
        }
        .padding(12)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// What the sheet is changing.
enum NetChangeTarget: Identifiable, Hashable {
    case service(device: String)
    case firewall
    var id: String {
        switch self {
        case .service(let device): "service:" + device
        case .firewall: "firewall"
        }
    }
}

/// The plan for a list of changes, worked out once for the sheet to draw.
struct NetChangePreview {
    struct Step: Identifiable {
        var id: Int
        var title: String
        var warnings: [String]
        var commands: [String]
    }
    var steps: [Step] = []
    var problems: [String] = []
    var undo: [String] = []

    init(_ changes: [NetChange], settings: NetSettings, context: NetChangeContext) {
        var now = settings
        for (index, change) in changes.enumerated() {
            steps.append(Step(id: index, title: change.title, warnings: NetChangePlan.warnings(change, current: now, context: context),
                              commands: NetChangePlan.commands(for: change).map(\.text)))
            now = now.applying(change)
        }
        guard !changes.isEmpty else { return }
        let checked = NetChangeEngine.check(changes, current: settings, context: context)
        problems = checked.problems
        undo = checked.inverses.flatMap { NetChangePlan.commands(for: $0).map(\.text) }
    }
}

struct NetworkChangeSheet: View {
    var target: NetChangeTarget
    var snapshot: NetworkSnapshot
    var settings: NetSettings
    /// The paired Mac being changed. Nil for this Mac.
    var machine: RemoteGroup? = nil
    var close: () -> Void
    @ObservedObject private var store = NetworkChangeStore.shared
    @State private var draft: NetServiceDraft
    @State private var firewallOn: Bool
    @State private var stealth: Bool
    @State private var blockAll: Bool

    /// `draft` starts the form somewhere other than "no change", for screenshots.
    init(target: NetChangeTarget, snapshot: NetworkSnapshot, settings: NetSettings, draft: NetServiceDraft? = nil, machine: RemoteGroup? = nil, close: @escaping () -> Void) {
        self.machine = machine
        self.target = target
        self.snapshot = snapshot
        self.settings = settings
        self.close = close
        var start = NetServiceDraft(service: "", settings: settings)
        if case .service(let device) = target, let name = settings.service(device: device) {
            start = NetServiceDraft(service: name, settings: settings, interface: snapshot.interface(device))
        }
        _draft = State(initialValue: draft ?? start)
        _firewallOn = State(initialValue: settings.firewallOn ?? false)
        _stealth = State(initialValue: settings.stealth ?? false)
        _blockAll = State(initialValue: settings.blockAll ?? false)
    }

    private var service: String? {
        if case .service(let device) = target { return settings.service(device: device) }
        return nil
    }

    private var changes: [NetChange] {
        if let service { return draft.changes(service: service, settings: settings) }
        var out: [NetChange] = []
        if let on = settings.firewallOn, on != firewallOn { out.append(.firewallOn(firewallOn)) }
        if let on = settings.stealth, on != stealth { out.append(.firewallStealth(stealth)) }
        if let on = settings.blockAll, on != blockAll { out.append(.firewallBlockAll(blockAll)) }
        return out
    }

    private var context: NetChangeContext {
        .local(snapshot: snapshot, settings: settings, remote: machine != nil, taken: store.taken(except: machine?.id, local: machine == nil ? nil : NetworkStore.shared.snapshot))
    }

    var body: some View {
        let changes: [NetChange] = self.changes
        let context: NetChangeContext = self.context
        let preview = NetChangePreview(changes, settings: settings, context: context)
        let ready: Bool = machine.map { store.remote[$0.id]?.pending == nil } ?? (store.helperReady && store.status?.pending == nil)
        let what: String = service.map { "Change \($0)" } ?? "Change the firewall"
        VStack(alignment: .leading, spacing: 14) {
            Text(what + (machine.map { " on \($0.name)" } ?? "")).font(rounded(20, .bold))
            if service != nil { serviceForm } else { firewallForm }
            Divider()
            plan(preview)
            if machine == nil, !store.helperReady { helper }
            if machine != nil {
                Text("The change is made on the other Mac. It keeps it only if your \"keep\" reaches it over the network, so a change that cuts it off is undone there.")
                    .font(rounded(11)).foregroundStyle(Palette.dim).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Change, then ask me to keep it") {
                    if let machine { store.remoteApply(machine, changes: changes) } else { store.apply(changes, context: context) }
                    close()
                }
                .buttonStyle(.borderedProminent)
                .disabled(changes.isEmpty || !preview.problems.isEmpty || !ready)
            }
        }
        .padding(20).frame(width: 560)
        .background(Palette.panel)
    }

    private func field(_ title: String, _ text: Binding<String>, _ hint: String) -> some View {
        HStack {
            Text(title).font(rounded(12)).foregroundStyle(Palette.dim).frame(width: 120, alignment: .leading)
            TextField(hint, text: text).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
        }
    }

    @ViewBuilder private var serviceForm: some View {
        Toggle("Service is on", isOn: $draft.enabled)
        Picker("Address", selection: $draft.manual) {
            Text("From DHCP").tag(false)
            Text("Manual").tag(true)
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
        if draft.manual {
            field("Address", $draft.ip, "192.0.2.10")
            field("Subnet mask", $draft.mask, "255.255.255.0")
            field("Router", $draft.router, "192.0.2.1")
        }
        field("DNS servers", $draft.dns, "empty: from the network")
        field("Search domains", $draft.search, "empty: from the network")
        Toggle("First in the service order", isOn: $draft.first)
            .disabled(service.map { settings.order.first == $0 } ?? true)
    }

    @ViewBuilder private var firewallForm: some View {
        if settings.firewallOn == nil {
            Text("The firewall's state could not be read, so it cannot be changed from here.").font(rounded(12)).foregroundStyle(Palette.warn)
        } else {
            Toggle("Firewall is on", isOn: $firewallOn)
            Toggle("Stealth mode", isOn: $stealth)
            Toggle("Block all incoming connections", isOn: $blockAll)
        }
    }

    @ViewBuilder private func plan(_ preview: NetChangePreview) -> some View {
        Text("WHAT WILL HAPPEN").font(rounded(11, .bold)).kerning(1).foregroundStyle(Palette.dim)
        if preview.steps.isEmpty {
            Text("Nothing yet. Change something above.").font(rounded(12)).foregroundStyle(Palette.dim)
        }
        ForEach(preview.steps) { step in
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).font(rounded(13, .semibold))
                ForEach(step.warnings, id: \.self) { Text("▲ " + $0).font(rounded(12)).foregroundStyle(Palette.warn).fixedSize(horizontal: false, vertical: true) }
                ForEach(step.commands, id: \.self) { Text($0).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.dim).textSelection(.enabled) }
            }
        }
        ForEach(preview.problems, id: \.self) { Text($0).font(rounded(12, .semibold)).foregroundStyle(Palette.bad).fixedSize(horizontal: false, vertical: true) }
        if !preview.undo.isEmpty {
            Text("After 60 seconds, unless you keep the change, the helper runs:").font(rounded(12)).foregroundStyle(Palette.dim)
            ForEach(preview.undo, id: \.self) { Text($0).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.dim).textSelection(.enabled) }
        }
    }

    @ViewBuilder private var helper: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(store.status == nil
                 ? "Changing settings needs a one-time administrator step, which installs a small helper that runs as root."
                 : "The helper is from another version of Drive Manager. Install it again to update it.")
                .font(rounded(12)).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Install the helper…") { store.installHelper() }
                Text("or in Terminal:").font(rounded(11)).foregroundStyle(Palette.dim)
            }
            Text(NetHelper.setupCommand).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.dim).textSelection(.enabled)
        }
        .padding(10).background(Color.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

enum NetworkChangeSamples {
    /// Draws the change sheet, or the countdown bar when `bar`, with made-up settings, in a
    /// window that is never shown. Real controls only draw inside a window.
    @MainActor
    static func write(to path: String, bar: Bool) -> Bool {
        _ = NSApplication.shared
        let store = NetworkChangeStore.shared
        var settings = NetSettings.sample
        settings.services["Ethernet"]?.device = "en0"
        var draft = NetServiceDraft(service: "Ethernet", settings: settings, interface: NetworkSnapshot.sample.interface("en0"))
        draft.dns = "192.0.2.53, 192.0.2.54"
        draft.manual = true
        let changes = draft.changes(service: "Ethernet", settings: settings)
        let start = Date()
        store.status = NetChangeStatus()
        if bar {
            store.status?.pending = NetPending(id: "sample", changes: changes, inverses: [], appliedAt: start, deadline: start.addingTimeInterval(60))
            store.status?.remaining = 42
        }
        let content: AnyView = bar
            ? AnyView(NetworkChangeBar().padding(.top, 8).frame(width: 900).background(Palette.bg))
            : AnyView(NetworkChangeSheet(target: .service(device: "en0"), snapshot: .sample, settings: settings, draft: draft) {})
        let host = NSHostingView(rootView: content.environment(\.colorScheme, .dark))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }
}
