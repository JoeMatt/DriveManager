import SwiftUI

private let mono = Font.system(size: 12, design: .monospaced)

// MARK: Rack

struct RackView: View {
    @EnvironmentObject var store: Store
    var lens: Lens
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(buildTree(store.visible)) { port in
                    Text("▸ " + port.title.uppercased() + (fmtLink(port.linkBps).map { " · \($0)" } ?? ""))
                        .font(.system(size: 10, design: .monospaced)).kerning(1.2).foregroundStyle(Palette.dim).padding(.top, 10)
                    ForEach(port.children) { rows($0, depth: 0) }
                    if let d = port.device { RackUnit(device: d, lens: lens) }
                }
            }
            .padding(.horizontal, 30).padding(.vertical, 12)
            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.line, lineWidth: 2))
            .frame(maxWidth: 1200).padding(20).frame(maxWidth: .infinity)
        }
    }

    private func rows(_ n: TreeNode, depth: Int) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 4) {
            if let d = n.device {
                RackUnit(device: d, lens: lens)
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(Palette.dim)
                    Text(n.title).font(.system(size: 13, weight: .bold, design: .monospaced))
                    Text("\(n.driveCount) drive\(n.driveCount == 1 ? "" : "s") share \(fmtLink(n.linkBps) ?? "this link")").font(mono).foregroundStyle(n.driveCount > 1 ? Palette.warn : Palette.dim)
                    Spacer()
                }
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(Palette.panel2, in: RoundedRectangle(cornerRadius: 4))
                ForEach(n.children) { rows($0, depth: depth + 1) }.padding(.leading, 28)
            }
        })
    }
}

struct RackUnit: View {
    @EnvironmentObject var store: Store
    var device: Device
    var lens: Lens
    var body: some View {
        let note = store.note(device)
        let b = lens.bucket(device, note)
        HStack(alignment: .center, spacing: 16) {
            HStack(spacing: 10) {
                LED(color: device.health(note))
                DevicePhoto(device: device, size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.name(device)).font(.system(size: 17, weight: .heavy, design: .monospaced)).lineLimit(1)
                    Text("\(device.vendor) \(device.model)".trimmingCharacters(in: .whitespaces)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.dim).lineLimit(1)
                    TagLine(device: device)
                }
            }.frame(width: 230, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                if !device.bays.isEmpty { BayStrip(bays: device.bays) }
                VolumeList(device: device)
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                SpeedLabel(note: note, color: b.color)
                Text(device.linkLabel).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.dim)
            }.frame(width: 110, alignment: .leading)
            VStack(alignment: .trailing, spacing: 4) {
                Badge(bucket: b)
                Text("\(fmtBytes(device.size)) \(device.media)").font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.dim)
            }.frame(width: 150, alignment: .trailing)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(LinearGradient(colors: [Palette.panel2, Palette.panel], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 4))
        .overlay(alignment: .leading) { Rectangle().fill(b.color).frame(width: 4).clipShape(RoundedRectangle(cornerRadius: 2)) }
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(store.selection == device.id ? Color.white : Palette.line))
        .opacity(device.connected ? 1 : 0.6)
        .contentShape(Rectangle()).onTapGesture { store.selection = device.id }
    }
}

// MARK: Wiring

struct WiringView: View {
    @EnvironmentObject var store: Store
    var lens: Lens
    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            HStack(alignment: .center, spacing: 0) {
                VStack(spacing: 2) {
                    Text(Host.current().localizedName ?? "This Mac").font(.system(size: 15, weight: .heavy, design: .monospaced))
                    Text("always on").font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.dim)
                }
                .padding(14).background(Palette.panel, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.purple, lineWidth: 2))
                Branches(nodes: buildTree(store.visible), lens: lens, inherited: Palette.line)
            }.padding(24)
        }
    }
}

private struct Branches: View {
    @EnvironmentObject var store: Store
    var nodes: [TreeNode]
    var lens: Lens
    var inherited: Color
    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(inherited).frame(width: 22, height: 3)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(nodes) { n in
                    let c = n.device.map { lens.bucket($0, store.note($0)).color } ?? Palette.dim
                    HStack(spacing: 0) {
                        Rectangle().fill(c).frame(width: 34, height: 3)
                        if let d = n.device { WireCard(device: d, lens: lens) } else {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(n.title).font(.system(size: 12, weight: .bold, design: .monospaced))
                                if n.id.hasPrefix("hub") || n.id.hasPrefix("tbsw") {
                                    Text("\(n.driveCount) drive\(n.driveCount == 1 ? "" : "s") · \(fmtLink(n.linkBps) ?? "") shared").font(.system(size: 10, design: .monospaced)).foregroundStyle(n.driveCount > 1 ? Palette.warn : Palette.dim)
                                }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8).frame(minWidth: 150, alignment: .leading)
                            .background(Palette.panel2, in: RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.line))
                            if !n.children.isEmpty { Branches(nodes: n.children, lens: lens, inherited: Palette.dim) }
                        }
                    }
                }
            }
            .padding(.vertical, 4)
            .overlay(alignment: .leading) { Rectangle().fill(inherited).frame(width: 3) }
        }
    }
}

private struct WireCard: View {
    @EnvironmentObject var store: Store
    var device: Device
    var lens: Lens
    var body: some View {
        let note = store.note(device)
        let b = lens.bucket(device, note)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                LED(color: device.health(note))
                DevicePhoto(device: device, size: 34)
                Text(store.name(device)).font(.system(size: 15, weight: .heavy, design: .monospaced))
                Spacer(minLength: 12)
                Badge(bucket: b)
            }
            Text("\(fmtBytes(device.size)) \(device.media) · \(device.linkLabel)" + (note.readMBs.map { String(format: " · %.0f MB/s", $0) } ?? "")).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.dim)
            TagLine(device: device)
            VolumeList(device: device, compact: true)
        }
        .padding(10).frame(width: 470, alignment: .leading)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .leading) { Rectangle().fill(b.color).frame(width: 5).clipShape(RoundedRectangle(cornerRadius: 2)) }
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(store.selection == device.id ? Color.white : Palette.line))
        .opacity(device.connected ? 1 : 0.6)
        .contentShape(Rectangle()).onTapGesture { store.selection = device.id }
    }
}

// MARK: Wall

struct WallView: View {
    @EnvironmentObject var store: Store
    var lens: Lens
    var body: some View {
        let groups = Dictionary(grouping: store.visible) { lens.bucket($0, store.note($0)) }
        let keys = groups.keys.sorted { $0.order < $1.order }
        ScrollView([.horizontal, .vertical]) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(keys, id: \.self) { k in
                    VStack(alignment: .leading, spacing: 12) {
                        Text("● " + k.label).font(.system(size: 12, weight: .bold, design: .monospaced)).kerning(1.2).foregroundStyle(k.color)
                        ForEach(groups[k] ?? []) { WallCard(device: $0, lens: lens) }
                    }.frame(width: 300, alignment: .topLeading)
                }
            }.padding(20)
        }
    }
}

private struct WallCard: View {
    @EnvironmentObject var store: Store
    var device: Device
    var lens: Lens
    var body: some View {
        let note = store.note(device)
        let b = lens.bucket(device, note)
        VStack(alignment: .leading, spacing: 6) {
            HStack { DevicePhoto(device: device, size: 44); Text(store.name(device)).font(.system(size: 17, weight: .heavy, design: .monospaced)); Spacer(); LED(color: device.health(note)) }
            Text("\(device.vendor) \(device.model)".trimmingCharacters(in: .whitespaces)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.dim).lineLimit(1)
            HStack(alignment: .firstTextBaseline) {
                Text(fmtBytes(device.size)).font(.system(size: 26, weight: .heavy, design: .monospaced))
                Spacer()
                SpeedLabel(note: note, color: b.color)
            }
            UsageBar(fraction: device.freeFraction.map { 1 - $0 })
            HStack {
                Text(device.linkLabel).foregroundStyle(Palette.blue)
                Spacer()
                Text(device.freeFraction.map { String(format: "%.0f%% free", $0 * 100) } ?? "").foregroundStyle(Palette.dim)
            }.font(.system(size: 11, design: .monospaced))
            if !device.bays.isEmpty { BayStrip(bays: Array(device.bays.prefix(8))).scaleEffect(0.82, anchor: .leading) }
            ForEach(device.volumes) { v in
                HStack { Text(v.name).lineLimit(1); Spacer(); Text("\(v.fs) · \(fmtBytes(v.used))").foregroundStyle(Palette.dim) }.font(.system(size: 11, design: .monospaced))
            }
            if !note.text.isEmpty { Text(note.text).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.dim).padding(.top, 2) }
            TagLine(device: device)
        }
        .padding(14)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(store.selection == device.id ? Color.white : Palette.line))
        .opacity(device.connected ? 1 : 0.6)
        .contentShape(Rectangle()).onTapGesture { store.selection = device.id }
    }
}

// MARK: Detail panel

struct TagLine: View {
    @EnvironmentObject var store: Store
    var device: Device
    var body: some View {
        let tags = (store.note(device).tags ?? []) + device.volumes.flatMap { store.volumeTags($0) }
        HStack(spacing: 4) {
            if let b = store.busy[device.id] { Text(b).foregroundStyle(Palette.warn) }
            ForEach(Array(Set(tags)).sorted(), id: \.self) { t in
                Text("#" + t).padding(.horizontal, 4).background(Palette.line, in: RoundedRectangle(cornerRadius: 3))
            }
        }.font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.blue).lineLimit(1)
    }
}

/// A comma-separated tag editor that saves when you press Return or leave the field.
struct TagField: View {
    var prompt: String
    var tags: [String]
    var save: ([String]) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        TextField(prompt, text: $text).textFieldStyle(.roundedBorder).font(.system(size: 11, design: .monospaced))
            .focused($focused)
            .onAppear { text = tags.joined(separator: ", ") }
            .onChange(of: tags) { _, new in if !focused { text = new.joined(separator: ", ") } }
            .onSubmit { save(parseTags(text)) }
            .onChange(of: focused) { _, f in if !f { save(parseTags(text)) } }
    }
}

struct DetailPanel: View {
    @EnvironmentObject var store: Store
    @State private var confirmSpeed = false
    var device: Device
    var body: some View {
        let note = store.note(device)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                DevicePhoto(device: device, size: 150).frame(maxWidth: .infinity)
                TextField("Nickname", text: Binding(get: { note.nickname }, set: { v in store.setNote(device.id) { $0.nickname = v } }))
                    .textFieldStyle(.plain).font(.system(size: 22, weight: .heavy, design: .monospaced))
                Picker("Role", selection: Binding(get: { note.role }, set: { v in store.setNote(device.id) { $0.role = v } })) {
                    ForEach(Role.allCases) { Text($0.label).tag($0) }
                }
                TextField("What it's for", text: Binding(get: { note.text }, set: { v in store.setNote(device.id) { $0.text = v } }), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                TagField(prompt: "Tags, comma separated (music, backup, games…)", tags: note.tags ?? []) { t in store.setNote(device.id) { $0.tags = t.isEmpty ? nil : t } }
                if device.connected {
                    HStack {
                        Button("Speed test") { confirmSpeed = true }.disabled(store.speedTestBlock(device) != nil || store.busy[device.id] != nil).help(store.speedTestBlock(device) ?? "Writes a 2 GB test file, reads it back and removes it")
                        if device.bus != "Internal" { Button("Eject") { store.eject(device) }.disabled(store.busy[device.id] != nil).help("Unmount every volume so it is safe to unplug") }
                        if let b = store.busy[device.id] { ProgressView().controlSize(.small); Text(b).font(mono).foregroundStyle(Palette.warn) }
                    }
                    .confirmationDialog("Run a speed test on \(store.name(device))?", isPresented: $confirmSpeed) {
                        Button("Write and read a 2 GB test file") { store.speedTest(device) }
                    } message: { Text("A temporary 2 GB file is written to the drive, read back and deleted. Nothing else on the drive is touched.") }
                }
                section("HARDWARE") {
                    if let mac = device.machineName { row("Mac", mac) }
                    row("Model", "\(device.vendor) \(device.model)")
                    row("Type", device.media)
                    row("Capacity", fmtBytes(device.size))
                    row("Used", fmtBytes(device.used))
                    row("Serial", device.serial ?? "—")
                    row("Disks", device.disks.joined(separator: ", "))
                }
                section("ROUTE") {
                    row("Connection", device.linkLabel)
                    ForEach(Array(device.route.enumerated()), id: \.offset) { i, h in
                        row(i == 0 ? "Port" : "Hub", h.name + (fmtLink(h.linkBps).map { " · \($0)" } ?? ""))
                    }
                }
                section("SPEED (MB/s, measured\(note.speedTestedAt.map { " " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""))") {
                    HStack {
                        Text("Read").foregroundStyle(Palette.dim)
                        TextField("—", value: Binding(get: { note.readMBs }, set: { v in store.setNote(device.id) { $0.readMBs = v } }), format: .number).frame(width: 70)
                        Text("Write").foregroundStyle(Palette.dim)
                        TextField("—", value: Binding(get: { note.writeMBs }, set: { v in store.setNote(device.id) { $0.writeMBs = v } }), format: .number).frame(width: 70)
                    }.font(mono)
                }
                if !device.alerts.isEmpty {
                    section("ALERTS") { ForEach(device.alerts, id: \.self) { Text("▲ " + $0).font(mono).foregroundStyle(Palette.bad) } }
                }
                if let a = device.advice, !a.isEmpty {
                    section("DROBO HISTORY") { Text(a).font(mono).foregroundStyle(Palette.warn).fixedSize(horizontal: false, vertical: true) }
                }
                if let smart = device.smart {
                    section("SMART HEALTH") {
                        ForEach(smart) { s in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack { LED(color: s.verdict == "passed" ? (s.concerns.isEmpty ? Palette.ok : Palette.warn) : s.verdict == "failed" ? Palette.bad : Palette.off).scaleEffect(0.7); Text("\(s.disk)  \(s.model)").lineLimit(1); Spacer(); Text(s.verdict).foregroundStyle(s.verdict == "failed" ? Palette.bad : Palette.dim) }
                                Text([s.raw(9).map { "\($0) h powered on" }, s.raw(194).map { "\($0) °C" } ?? s.raw(190).map { "\($0) °C" }, s.raw(5).map { "\($0) reallocated" }, s.raw(177).map { "wear count \($0)" }].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(Palette.dim)
                                ForEach(s.issues, id: \.self) { Text("▲ " + $0).foregroundStyle(Palette.bad).fixedSize(horizontal: false, vertical: true) }
                                ForEach(s.concerns, id: \.self) { Text("△ " + $0).foregroundStyle(Palette.warn).fixedSize(horizontal: false, vertical: true) }
                            }.font(.system(size: 11, design: .monospaced))
                        }
                    }
                }
                if !device.bays.isEmpty {
                    section("BAYS") {
                        ForEach(device.bays) { b in
                            HStack { LED(color: b.ok ? Palette.ok : Palette.bad).scaleEffect(0.7); Text("\(b.id)  \(fmtBytes(b.bytes))  \(b.model)").lineLimit(1); Spacer(); Text(b.status).foregroundStyle(b.ok ? Palette.dim : Palette.bad) }.font(.system(size: 11, design: .monospaced))
                        }
                    }
                }
                section("VOLUMES") {
                    ForEach(device.volumes) { v in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack { Text(v.name).bold(); Spacer(); Text(v.fs).foregroundStyle(v.fs == "exFAT" ? Palette.bad : Palette.dim) }
                            UsageBar(fraction: v.used.map { v.size > 0 ? Double($0) / Double(v.size) : 0 })
                            Text("\(fmtBytes(v.used)) of \(fmtBytes(v.size)) · \(v.id) on \(v.disk)" + (v.container.map { " · container \($0)" } ?? "")).foregroundStyle(Palette.dim)
                            Text(v.mount ?? "not mounted").foregroundStyle(Palette.dim)
                            if !v.roles.isEmpty { Text("role: " + v.roles.joined(separator: ", ")).foregroundStyle(Palette.warn) }
                            HStack {
                                TagField(prompt: "Tags for this volume", tags: store.volumeTags(v)) { store.setVolumeTags(v, $0) }
                                if device.connected && v.mount != "/" && v.mount != "/System/Volumes/Data" {
                                    Button(store.busy[v.busyKey] ?? (v.mount == nil ? "Mount" : "Unmount")) { store.mount(v, v.mount == nil) }.controlSize(.small).disabled(store.busy[v.busyKey] != nil)
                                }
                            }
                        }.font(.system(size: 11, design: .monospaced)).padding(.vertical, 3)
                    }
                }
                if !device.connected {
                    Button("Forget this drive", role: .destructive) { store.forget(device.id) }
                }
            }.padding(16)
        }
        .background(Palette.panel)
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 10, weight: .bold, design: .monospaced)).kerning(1.2).foregroundStyle(Palette.dim)
            content()
        }
    }
    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) { Text(k).foregroundStyle(Palette.dim).frame(width: 90, alignment: .leading); Text(v).textSelection(.enabled) }.font(mono)
    }
}
