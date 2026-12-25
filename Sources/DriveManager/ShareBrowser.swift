import Foundation

/// A file server found on the local network.
struct ShareHost: Identifiable, Hashable {
    var name: String      // as the server advertises itself, such as "Studio"
    var scheme: String    // smb, afp or nfs
    var host: String      // such as studio.local
    var port: Int
    var id: String { "\(scheme)://\(host.lowercased()):\(port)" }

    /// The server's address without a share, such as smb://studio.local.
    var url: URL? {
        var c = URLComponents()
        c.scheme = scheme
        c.host = host
        if port != NetworkShares.defaultPort(scheme) { c.port = port }
        return c.url
    }
}

/// Finds the file servers that advertise themselves with Bonjour: Macs with File Sharing on,
/// most NAS boxes, and Windows or Linux machines running an mDNS responder. It lists servers,
/// not shares: a server names its shares only after a sign-in (see `NetworkShares.choose`).
/// Use from the main thread.
final class ShareBrowser: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    static let schemes = ["_smb._tcp": "smb", "_afpovertcp._tcp": "afp", "_nfs._tcp": "nfs"]

    @Published private(set) var hosts: [ShareHost] = []
    private var browsers: [NetServiceBrowser] = []
    private var resolving: [NetService] = []
    private var found: [(service: NetService, host: ShareHost)] = []

    func start() {
        guard browsers.isEmpty else { return }
        for type in Self.schemes.keys {
            let browser = NetServiceBrowser()
            browser.delegate = self
            browser.searchForServices(ofType: type + ".", inDomain: "local.")
            browsers.append(browser)
        }
    }

    func stop() {
        browsers.forEach { $0.stop() }
        resolving.forEach { $0.stop() }
        browsers = []; resolving = []; found = []; hosts = []
    }

    /// What a resolved service says, or nil for a type this app does not mount.
    static func host(name: String, type: String, hostName: String, port: Int) -> ShareHost? {
        let type = type.hasSuffix(".") ? String(type.dropLast()) : type
        let host = hostName.hasSuffix(".") ? String(hostName.dropLast()) : hostName
        guard let scheme = schemes[type], !host.isEmpty else { return nil }
        return ShareHost(name: name, scheme: scheme, host: host, port: port > 0 ? port : NetworkShares.defaultPort(scheme))
    }

    private func publish() {
        let own = ProcessInfo.processInfo.hostName.lowercased()
        var seen = Set<String>()
        hosts = found.map(\.host)
            .filter { $0.host.lowercased() != own && seen.insert($0.id).inserted }
            .sorted { ($0.name.lowercased(), $0.scheme) < ($1.name.lowercased(), $1.scheme) }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        service.delegate = self
        resolving.append(service)
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        resolving.removeAll { $0 == service }
        found.removeAll { $0.service == service }
        publish()
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        resolving.removeAll { $0 == sender }
        guard let hostName = sender.hostName,
              let host = Self.host(name: sender.name, type: sender.type, hostName: hostName, port: sender.port) else { return }
        found.removeAll { $0.service == sender }
        found.append((sender, host))
        publish()
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        resolving.removeAll { $0 == sender }
    }
}
