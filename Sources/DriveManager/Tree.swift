import Foundation

/// The cable layout as a tree: port → hubs → drives. Rack and Wiring both draw from this.
final class TreeNode: Identifiable {
    let id: String
    var title: String
    var linkBps: Double?
    var device: Device?
    var children: [TreeNode] = []
    init(id: String, title: String, linkBps: Double? = nil, device: Device? = nil) {
        self.id = id; self.title = title; self.linkBps = linkBps; self.device = device
    }
    var driveCount: Int { (device != nil ? 1 : 0) + children.reduce(0) { $0 + $1.driveCount } }
}

func buildTree(_ devices: [Device]) -> [TreeNode] {
    var ports: [TreeNode] = []
    let drawer = TreeNode(id: "port:drawer", title: "Not plugged in")
    for d in devices {
        guard d.connected else { drawer.children.append(TreeNode(id: d.id, title: d.model, device: d)); continue }
        var level: [TreeNode] = ports
        var parent: TreeNode?
        for hop in d.route {
            if let n = level.first(where: { $0.id == hop.id }) { parent = n } else {
                let n = TreeNode(id: hop.id, title: hop.name, linkBps: hop.linkBps)
                if let parent { parent.children.append(n) } else { ports.append(n) }
                parent = n
            }
            level = parent!.children
        }
        let leaf = TreeNode(id: d.id, title: d.model, linkBps: d.linkBps, device: d)
        if let parent { parent.children.append(leaf) } else { ports.append(leaf) }
    }
    // This Mac's ports first, then one entry per paired Mac.
    func rank(_ id: String) -> String { id == "port:internal" ? "0" : id.hasPrefix("port:tb") ? "1" + id : id.hasPrefix("mac:") ? "3" + id : "2" + id }
    ports.sort { rank($0.id) < rank($1.id) }
    if !drawer.children.isEmpty { ports.append(drawer) }
    return ports
}
