import AppKit
import SwiftUI

/// The outline, click handling and right-click menu every drive card shares.
struct DriveCard: ViewModifier {
    @EnvironmentObject var store: Store
    var device: Device
    var radius: CGFloat
    @AppStorage("layout") private var layout = Layout.rack
    @AppStorage("lens") private var lens = Lens.role

    func body(content: Content) -> some View {
        let on = store.picked.contains(device.id)
        content
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(on ? Color.white : Palette.line, lineWidth: on && store.picked.count > 1 ? 2 : 1))
            .opacity(device.connected && !store.isIgnored(device) ? 1 : 0.6)
            .contentShape(Rectangle())
            .onTapGesture {
                let keys = NSEvent.modifierFlags
                store.pick(device, toggle: keys.contains(.command), range: keys.contains(.shift),
                           order: displayOrder(store.visible, wall: layout == .wall, bucket: { lens.bucket($0, store.note($0)) }))
            }
            .contextMenu { DriveActions(devices: on ? store.pickedDevices : [device]) }
    }
}

/// Drive ids in the order the views draw them: Rack and Wiring follow the cable tree, Wall goes
/// column by column through the lens's groups.
func displayOrder(_ devices: [Device], wall: Bool, bucket: (Device) -> Bucket) -> [String] {
    if wall {
        let groups = Dictionary(grouping: devices, by: bucket)
        return groups.keys.sorted { $0.order < $1.order }.flatMap { groups[$0] ?? [] }.map(\.id)
    }
    func flat(_ nodes: [TreeNode]) -> [String] { nodes.flatMap { flat($0.children) + ($0.device.map { [$0.id] } ?? []) } }
    return flat(buildTree(devices))
}

/// Ignore, eject and forget for one drive or many. Used by the right-click menu and the side panel.
struct DriveActions: View {
    @EnvironmentObject var store: Store
    var devices: [Device]

    var body: some View {
        let count = devices.count == 1 ? "" : " \(devices.count) drives"
        let ignored = devices.filter(store.isIgnored)
        let ejectable = devices.filter(store.mayEject)
        let unplugged = devices.filter { !$0.connected }
        if ignored.count < devices.count {
            Button("Ignore" + count) { store.setIgnored(devices, true) }
                .help("Hide from every view and the menu bar. Show them again from the Show menu.")
        }
        if !ignored.isEmpty {
            Button("Stop ignoring" + (ignored.count == 1 ? "" : " \(ignored.count) drives")) { store.setIgnored(ignored, false) }
        }
        if !ejectable.isEmpty {
            Button("Eject" + (ejectable.count == 1 ? "" : " \(ejectable.count) drives")) { ejectable.filter(store.mayEject).forEach(store.eject) }
        }
        if !unplugged.isEmpty {
            Button("Forget" + (unplugged.count == 1 ? "" : " \(unplugged.count) unplugged drives"), role: .destructive) { store.forget(unplugged) }
                .help("Removes the nickname, role, tags and notes of drives that are not plugged in")
        }
    }
}

/// The side panel when more than one drive is selected.
struct BulkPanel: View {
    @EnvironmentObject var store: Store
    var devices: [Device]

    var body: some View {
        // Tags every selected drive has; adding one adds it to all of them.
        let shared = devices.map { Set(store.note($0).tags ?? []) }.reduce(Set<String>?.none) { a, b in a.map { $0.intersection(b) } ?? b } ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("\(devices.count) drives selected").font(.system(size: 22, weight: .heavy, design: .monospaced))
                Text("Command-click adds or removes a drive. Shift-click selects a run.").font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.dim)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(devices) { d in
                        HStack(spacing: 8) {
                            LED(color: d.health(store.note(d))).scaleEffect(0.7)
                            Text(store.name(d)).lineLimit(1)
                            Spacer()
                            Text(store.isIgnored(d) ? "ignored" : d.linkLabel).foregroundStyle(Palette.dim)
                        }.font(.system(size: 12, design: .monospaced))
                    }
                }
                Picker("Role for all", selection: Binding(get: { () -> Role? in
                    let roles = Set(devices.map { store.note($0).role }); return roles.count == 1 ? roles.first : nil
                }, set: { v in if let v { for d in devices { store.setNote(d.id) { $0.role = v } } } })) {
                    Text("Mixed").tag(Role?.none)
                    ForEach(Role.allCases) { Text($0.label).tag(Role?.some($0)) }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("TAGS ON ALL OF THEM").font(.system(size: 10, weight: .bold, design: .monospaced)).kerning(1.2).foregroundStyle(Palette.dim)
                    TagEditor(prompt: "Add a tag to every selected drive", tags: shared.sorted()) { next in
                        let added = Set(next).subtracting(shared), removed = shared.subtracting(next)
                        for d in devices {
                            store.setNote(d.id) { n in
                                let tags = (n.tags ?? []).filter { !removed.contains($0) }
                                let all = tags + next.filter { added.contains($0) && !tags.contains($0) }
                                n.tags = all.isEmpty ? nil : all
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 8) { DriveActions(devices: devices) }
                Button("Clear selection") { store.selection = nil }
            }.padding(16)
        }
        .background(Palette.panel)
    }
}
