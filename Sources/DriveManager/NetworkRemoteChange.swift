import DriveLink
import LocalAuthentication
import SwiftUI

// Changing a paired Mac's network settings. The other Mac does everything itself: it reads its
// own settings, checks the change against its own picture, and hands it to its own helper, which
// only accepts it when "paired Macs may ask" was switched on at that Mac. This Mac only asks,
// and later says "keep". If that word cannot get through, the other Mac undoes the change.

/// What a Mac tells a paired Mac so that one can fill in the change sheet.
struct RemoteNetSettings: Codable {
    var settings: NetSettings
    var snapshot: NetworkSnapshot
}

struct RemoteNetChange: Codable {
    var changes: [NetChange]
}

struct RemoteNetID: Codable {
    var id: String
}

struct RemoteNetReply: Codable {
    var ok: Bool
    var problems: [String] = []
    /// Nil when the other Mac has no helper.
    var status: NetChangeStatus? = nil
}

private func rounded(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .rounded) }

/// Answering a paired Mac. Kept apart from the app's stores so it can be rehearsed in tests:
/// `client` is the way to the helper and `picture` reads this Mac's own settings and network.
enum RemoteNetServing {
    static let noHelper = "The network helper is not installed on that Mac."

    static func status(client: NetHelperClient = NetHelperClient()) -> RemoteNetReply {
        let status = client.status
        return RemoteNetReply(ok: status != nil, problems: status == nil ? [noHelper] : [], status: status)
    }

    /// A paired Mac asks for a change. The picture the checks run against is this Mac's own,
    /// read now; nothing the other Mac says about this Mac's network is believed.
    static func apply(_ request: RemoteNetChange, from name: String, taken: [String: String], client: NetHelperClient = NetHelperClient(),
                      picture: () -> (settings: NetSettings, snapshot: NetworkSnapshot) = { (SystemNetSettings().read(), NetworkScanner.scan()) }) -> RemoteNetReply {
        let now = picture()
        let context = NetChangeContext.local(snapshot: now.snapshot, settings: now.settings, remote: true, taken: taken)
        guard let reply = client.send(NetHelperRequest(op: "apply", changes: request.changes, context: context, from: name)) else {
            return RemoteNetReply(ok: false, problems: [noHelper])
        }
        return RemoteNetReply(ok: reply.ok, problems: reply.problems, status: reply.status)
    }

    /// Keeps ("confirm") or undoes ("revert") a waiting change, but only one that this same
    /// paired Mac asked for. A change made at this Mac is not a paired Mac's to settle.
    static func settle(_ op: String, id: String?, from name: String, client: NetHelperClient = NetHelperClient()) -> RemoteNetReply {
        guard let status = client.status else { return RemoteNetReply(ok: false, problems: [noHelper]) }
        guard let pending = status.pending, pending.remote, pending.from == name, id == nil || pending.id == id else {
            return RemoteNetReply(ok: false, problems: ["No change asked for by this Mac is waiting there. It may already have been undone."], status: status)
        }
        guard let reply = client.send(NetHelperRequest(op: op, id: pending.id)) else { return RemoteNetReply(ok: false, problems: [noHelper]) }
        return RemoteNetReply(ok: reply.ok, problems: reply.problems, status: reply.status)
    }
}

extension Store {
    func remoteNetSettings() async -> RemoteNetSettings {
        await Task.detached(priority: .userInitiated) {
            RemoteNetSettings(settings: SystemNetSettings().read(), snapshot: NetworkScanner.scan())
        }.value
    }

    func remoteNetStatus() async -> RemoteNetReply {
        await Task.detached { RemoteNetServing.status() }.value
    }

    func remoteNetApply(_ request: RemoteNetChange, from name: String) async -> RemoteNetReply {
        let taken = NetworkChangeStore.shared.taken()
        return await Task.detached(priority: .userInitiated) { RemoteNetServing.apply(request, from: name, taken: taken) }.value
    }

    func remoteNetSettle(_ op: String, id: String?, from name: String) async -> RemoteNetReply {
        await Task.detached(priority: .userInitiated) { RemoteNetServing.settle(op, id: id, from: name) }.value
    }
}

extension NetworkChangeStore {
    // MARK: Asking a paired Mac

    private func ask<T: Decodable>(_ machine: String, _ method: String, _ value: some Encodable, as type: T.Type) async throws -> T {
        guard let request = drives?.remoteRequest else { throw LinkError.remote("Not connected to that Mac.") }
        return try LinkBody.decode(type, from: try await request(machine, method, try LinkBody.encode(value)))
    }

    /// The answer, or nil when it takes longer than `seconds`. A Mac that was just cut off does
    /// not answer at all, and the countdown on screen must not wait two minutes to find out.
    private func quick<T>(_ seconds: Double, _ body: @escaping @MainActor () async throws -> T) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            var done = false
            Task { @MainActor in
                let value = try? await body()
                if !done { done = true; continuation.resume(returning: value) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds))
                if !done { done = true; continuation.resume(returning: nil) }
            }
        }
    }

    private func describe(_ error: Error) -> String { (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }

    /// The person at this Mac shows it is them (Touch ID or the account password) before a
    /// change is asked of another Mac.
    static func confirmPresence(_ reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    func remoteSettings(_ machine: String) async -> Result<RemoteNetSettings, LinkError> {
        do { return .success(try await ask(machine, "networkSettings", LinkEmpty(), as: RemoteNetSettings.self)) }
        catch { return .failure(.remote(describe(error))) }
    }

    func remoteApply(_ machine: RemoteGroup, changes: [NetChange]) {
        guard !busy else { return }
        busy = true
        problems = []
        Task {
            defer { busy = false }
            guard await Self.confirmPresence("change network settings on \(machine.name)") else {
                problems = ["Not confirmed, so nothing was asked of \(machine.name)."]
                return
            }
            do {
                let reply = try await ask(machine.id, "networkChange", RemoteNetChange(changes: changes), as: RemoteNetReply.self)
                problems = reply.problems
                if reply.ok, let status = reply.status, status.pending != nil {
                    remote[machine.id] = status
                    watchRemote(machine.id)
                }
            } catch {
                problems = [describe(error)]
            }
        }
    }

    /// Follows the other Mac's countdown. When it stops answering, the bar says so and counts
    /// on by itself: the other Mac is undoing the change with nobody's help.
    private func watchRemote(_ machine: String) {
        Task {
            // The other Mac's countdown, kept on this Mac's clock for when it stops answering.
            var deadline = Date().addingTimeInterval(Double(remote[machine]?.remaining ?? 0))
            while let shown = remote[machine], shown.pending != nil {
                try? await Task.sleep(for: .seconds(1))
                let reply = await quick(4) { try await self.ask(machine, "networkStatus", LinkEmpty(), as: RemoteNetReply.self) }
                if let status = reply?.status {
                    remoteLost.remove(machine)
                    deadline = Date().addingTimeInterval(Double(status.remaining))
                    remote[machine] = status.pending == nil ? nil : status
                } else if Date() > deadline.addingTimeInterval(15) {
                    // Silent well past its countdown. Its helper undoes the change without anyone's help.
                    remote[machine] = nil
                    problems = ["The other Mac did not answer before its countdown ended. Its helper was set to put the old settings back by itself."]
                } else {
                    remoteLost.insert(machine)
                    var counted = shown
                    counted.remaining = max(0, Int(deadline.timeIntervalSinceNow.rounded(.up)))
                    remote[machine] = counted
                }
            }
            remoteLost.remove(machine)
            if let drives { NetworkLanStore.shared.refresh(drives) }
        }
    }

    private func settle(_ machine: String, _ method: String, id: String?) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            let reply = await quick(10) { try await self.ask(machine, method, RemoteNetID(id: id ?? ""), as: RemoteNetReply.self) }
            if let reply {
                problems = reply.problems
                if reply.ok { remote[machine] = nil }
            } else {
                problems = ["The other Mac did not answer. If it cannot be reached, it puts its old settings back when its countdown ends."]
            }
        }
    }

    func remoteKeep(_ machine: String) { settle(machine, "networkKeep", id: remote[machine]?.pending?.id) }
    func remoteUndo(_ machine: String) { settle(machine, "networkUndo", id: remote[machine]?.pending?.id) }

    /// Switches "paired Macs may ask for changes" on this Mac. Needs an administrator, like a change.
    func allowRemote(_ allow: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            let reply: NetHelperReply? = await Task.detached {
                guard let token = NetAuthorization.ask() else { return NetHelperReply(ok: false, problems: ["An administrator did not approve, so nothing was changed."]) }
                return withExtendedLifetime(token) { NetHelperClient().send(NetHelperRequest(op: "allowRemote", allow: allow, auth: token.form)) }
            }.value
            busy = false
            if let reply { status = reply.status; problems = reply.problems } else { problems = ["The network helper did not answer."] }
        }
    }
}

/// Changing a paired Mac: pick what to change, then the same sheet as for this Mac.
struct RemoteNetworkChangeSheet: View {
    var machine: RemoteGroup
    var close: () -> Void
    @ObservedObject private var store = NetworkChangeStore.shared
    @State private var loaded: RemoteNetSettings?
    @State private var failure: String?
    @State private var target = NetChangeTarget.firewall

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let loaded {
                Picker("Change", selection: $target) {
                    ForEach(loaded.settings.order, id: \.self) { name in
                        if let device = loaded.settings.services[name]?.device { Text(name).tag(NetChangeTarget.service(device: device)) }
                    }
                    Text("Firewall").tag(NetChangeTarget.firewall)
                }
                .fixedSize().padding([.top, .horizontal], 20)
                NetworkChangeSheet(target: target, snapshot: loaded.snapshot, settings: loaded.settings, machine: machine, close: close).id(target)
            } else {
                VStack(spacing: 12) {
                    if let failure {
                        Text(failure).font(rounded(13)).foregroundStyle(Palette.warn).fixedSize(horizontal: false, vertical: true)
                    } else {
                        ProgressView("Reading \(machine.name)'s settings…")
                    }
                    Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                }.padding(40).frame(width: 560)
            }
        }
        .background(Palette.panel)
        .task {
            switch await store.remoteSettings(machine.id) {
            case .success(let found):
                if let first = found.settings.order.first, let device = found.settings.services[first]?.device { target = .service(device: device) }
                loaded = found
            case .failure(let error):
                failure = error.errorDescription ?? "That Mac did not answer."
            }
        }
    }
}
