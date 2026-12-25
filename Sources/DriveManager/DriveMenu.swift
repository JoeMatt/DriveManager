import AppKit
import SwiftUI

enum MenuIconStyle: String, CaseIterable {
    case filled = "Filled"
    case outline = "Outline"
    case color = "Color"

    static let initial = MenuIconStyle.outline

    var image: Image {
        guard let url = Bundle.main.url(forResource: "MenuDriveManager" + rawValue,
                                        withExtension: "png", subdirectory: "Artwork"),
              let icon = NSImage(contentsOf: url) else {
            return Image(systemName: "externaldrive")
        }
        icon.isTemplate = self != .color
        return Image(nsImage: icon)
    }
}

struct MenuIconPicker: View {
    @AppStorage("menuIconStyle") private var style = MenuIconStyle.initial

    var body: some View {
        Picker("Menu bar icon style", selection: $style) {
            ForEach(MenuIconStyle.allCases, id: \.self) { choice in
                Text(choice.rawValue).tag(choice)
            }
        }
    }
}

struct DriveMenuLabel: View {
    @AppStorage("menuIconStyle") private var style = MenuIconStyle.initial
    @ObservedObject var store: Store

    var body: some View {
        let disks = store.inventory.devices.filter { $0.connected && !store.isIgnored($0) }
        let health = disks.map(DriveMenuHealth.init)
        let status = health.contains(.attention) ? "Drive needs attention"
            : health.contains(.unknown) ? "SMART status unknown"
            : health.contains(.passed) ? "SMART checks passed" : "Drive Manager"
        (health.contains(.attention) ? Image(systemName: "externaldrive.badge.exclamationmark") : style.image)
            .accessibilityLabel(status)
            .task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(600)) } catch { break }
                    store.refresh()
                }
            }
    }
}

struct DriveMenu: View {
    @EnvironmentObject private var store: Store
    @Environment(\.openWindow) private var openWindow
    @State private var selectedID: Device.ID?
    @State private var showOffline = false
    @State private var optionHeld = false
    @State private var modifierMonitor: Any?
    @State private var pendingEject: Device?

    private var connected: [Device] { store.inventory.devices.filter { $0.connected && !store.isIgnored($0) } }
    private var offline: [Device] { store.inventory.devices.filter { !$0.connected && !store.isIgnored($0) } }
    private var selected: Device? { store.inventory.devices.first { $0.id == selectedID } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let message = store.message {
                HStack(alignment: .top) {
                    Text(message).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                    iconButton("Dismiss message", symbol: "xmark") { store.message = nil }
                }
                .padding(12)
                .background(Palette.panel2)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let selected {
                        deviceDetails(selected)
                    } else if store.loading {
                        ProgressView("Reading drives…").controlSize(.small).padding(10)
                    } else {
                        if connected.isEmpty {
                            Text("No drives connected").foregroundStyle(.secondary).padding(10)
                        }
                        ForEach(connected) { deviceRow($0) }
                        if !offline.isEmpty {
                            DisclosureGroup("Disconnected (\(offline.count))", isExpanded: $showOffline) {
                                VStack(spacing: 6) {
                                    ForEach(offline) { deviceRow($0) }
                                }.padding(.top, 6)
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(7)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 380)
            Divider()
            HStack {
                Text(optionHeld ? "Extended stats" : "Hold ⌥ for extended stats")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Open Drive Manager") {
                    if let selected { store.selection = selected.id }
                    openWindow(id: driveManagerWindowID)
                    NSApp.activate()
                }
                SettingsLink { Image(systemName: "gearshape").accessibilityLabel("Settings") }
                    .help("Settings (⌘,)")
            }
            .controlSize(.small)
            .padding(10)
        }
        .frame(width: 408)
        .background(.regularMaterial)
        .preferredColorScheme(.dark)
        .onAppear {
            optionHeld = NSEvent.modifierFlags.contains(.option)
            modifierMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                optionHeld = event.modifierFlags.contains(.option)
                return event
            }
        }
        .onDisappear {
            if let modifierMonitor { NSEvent.removeMonitor(modifierMonitor) }
            modifierMonitor = nil
            pendingEject = nil
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if selected != nil {
                iconButton("Back to drives", symbol: "chevron.left") {
                    selectedID = nil
                    pendingEject = nil
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(selected.map(store.name) ?? "Drive Manager")
                    .font(.headline).lineLimit(1)
                Text(selected?.model ?? "\(connected.count) connected")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            iconButton("Refresh drive stats", symbol: "arrow.clockwise") { store.refresh(forceSmart: true) }
                .disabled(store.loading)
        }
        .padding(12)
    }

    private func deviceRow(_ device: Device) -> some View {
        Button {
            selectedID = device.id
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "externaldrive.fill")
                    .foregroundStyle(device.connected ? Palette.blue : Palette.dim)
                    .frame(width: 23)
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.name(device)).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(deviceCaption(device)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if optionHeld, device.connected, let used = usage(device) {
                        Text("\(fmtBytes(used)) used").font(.caption.monospacedDigit())
                    }
                }
                Spacer(minLength: 4)
                healthBadge(DriveMenuHealth(device))
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(8)
            .contentShape(Rectangle())
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func deviceCaption(_ device: Device) -> String {
        let formats = Set(device.volumes.map(\.fs).filter { !$0.isEmpty }).sorted()
        let speed = fmtLink(device.linkBps).map { [$0 + " link"] } ?? []
        return ([device.bus, fmtBytes(device.size)] + speed + formats).joined(separator: " · ")
    }

    private func deviceDetails(_ device: Device) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                tag(device.bus)
                if device.media != "?" { tag(device.media) }
                if let link = fmtLink(device.linkBps) { tag(link + " link") }
                Spacer(minLength: 0)
                healthBadge(DriveMenuHealth(device))
            }
            if let used = usage(device) {
                UsageBar(fraction: device.size > 0 ? Double(used) / Double(device.size) : nil)
                Text("\(fmtBytes(used)) used of \(fmtBytes(device.size))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else {
                Text("\(fmtBytes(device.size)) capacity")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            let note = store.note(device)
            if let read = note.readMBs {
                Text(String(format: "Saved read %.0f MB/s", read)
                     + (note.writeMBs.map { String(format: " · write %.0f MB/s", $0) } ?? ""))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if device.connected {
                if !device.volumes.isEmpty {
                    Text("Volumes (\(device.volumes.count))").font(.subheadline.bold())
                    ForEach(device.volumes) { volumeRow($0, on: device) }
                } else {
                    Text("No volumes detected").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(device.smart ?? []) { smartRow($0) }
                if optionHeld { deviceIdentity(device, note: note) }
                if isExternal(device) { ejectControls(device) }
            } else {
                Text("Reconnect this drive to see its volumes and current SMART status.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 8))
    }

    private func volumeRow(_ volume: Volume, on device: Device) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(volume.name).font(.subheadline.weight(.medium)).lineLimit(1)
                if !volume.fs.isEmpty { tag(volume.fs) }
                Spacer(minLength: 0)
                if isExternal(device) {
                    Button(volume.mount == nil ? "Mount" : "Unmount") {
                        guard canManage(device),
                              let current = store.inventory.devices.first(where: { $0.id == device.id }),
                              current.volumes.contains(volume) else { return }
                        store.mount(volume, volume.mount == nil)
                    }
                    .disabled(!canManage(device))
                }
            }
            if let used = volume.used, volume.size > 0 {
                UsageBar(fraction: Double(used) / Double(volume.size))
                Text("\(fmtBytes(used)) used of \(fmtBytes(volume.size))\(volume.container == nil ? "" : " shared capacity")")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else {
                Text(volume.mount == nil ? "Unmounted" : "Mounted").font(.caption).foregroundStyle(.secondary)
            }
            let tags = store.volumeTags(volume)
            if !tags.isEmpty {
                Text(tags.joined(separator: " · ")).font(.caption).foregroundStyle(Palette.blue)
            }
            if optionHeld {
                Text([volume.id, volume.mount].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .padding(8)
        .background(Palette.panel2, in: RoundedRectangle(cornerRadius: 6))
        .controlSize(.small)
    }

    private func smartRow(_ disk: SmartDisk) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(disk.model.isEmpty ? disk.disk : disk.model)
                .font(.subheadline.weight(.medium))
            let verdict = ["passed": "Passed", "failed": "Failed"][disk.verdict] ?? "Unknown"
            Text("\(disk.disk) · SMART \(verdict)")
                .font(.caption)
                .foregroundStyle(disk.verdict == "failed" ? Palette.bad : .secondary)
            if optionHeld {
                if let firmware = disk.firmware { Text("Firmware \(firmware)") }
                if let test = disk.selfTest {
                    if !test.status.isEmpty { Text(test.status) }
                    if let errors = test.ataErrorCount { Text("ATA errors \(errors)") }
                }
                ForEach(Array((disk.concerns + disk.issues).enumerated()), id: \.offset) { _, issue in
                    Text(issue).foregroundStyle(Palette.warn)
                }
                ForEach(disk.attrs) { attribute in
                    HStack(alignment: .firstTextBaseline) {
                        Text(attribute.name.isEmpty ? "Attribute \(attribute.id)" : attribute.name.replacingOccurrences(of: "_", with: " "))
                        Spacer()
                        Text(attribute.display).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.caption)
        .padding(8)
        .background(Palette.panel2, in: RoundedRectangle(cornerRadius: 6))
    }

    private func deviceIdentity(_ device: Device, note: Note) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let serial = device.serial { Text("Serial \(serial)") }
            Text(device.disks.joined(separator: ", "))
            let route = device.route.map(\.name).joined(separator: " → ")
            if !route.isEmpty { Text(route) }
            if let timestamp = note.speedTestedAt {
                Text("Benchmark \(timestamp.formatted(date: .abbreviated, time: .shortened))")
            }
            if let tags = note.tags, !tags.isEmpty { Text(tags.joined(separator: " · ")) }
            ForEach(Array(device.alerts.enumerated()), id: \.offset) { _, alert in
                Text(alert).foregroundStyle(Palette.warn)
            }
            if let f = LinkAdvisor.finding(for: device, note: note) {
                Text(f.title + ". " + f.advice).foregroundStyle(f.confirmed ? Palette.warn : .secondary)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
    }

    private func ejectControls(_ device: Device) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let pendingEject, pendingEject.id == device.id {
                Text("Unmount all volumes on \(store.name(device)) before disconnecting it?")
                    .font(.caption)
                HStack {
                    Button("Cancel") { self.pendingEject = nil }
                    Button("Eject Device") {
                        self.pendingEject = nil
                        guard canManage(device), pendingEject.disks == device.disks,
                              pendingEject.volumes.map(\.key) == device.volumes.map(\.key) else { return }
                        store.eject(device)
                    }
                    .disabled(!canManage(device))
                }
            } else {
                Button { pendingEject = device } label: {
                    Label("Eject to Disconnect…", systemImage: "eject")
                }
                .disabled(!canManage(device))
            }
        }
        .controlSize(.small)
    }

    private func isExternal(_ device: Device) -> Bool {
        device.connected && !device.disks.isEmpty && device.bus != "Internal"
            && device.route.first?.id != "port:internal"
            && !device.volumes.contains { $0.mount == "/" || $0.mount == "/System/Volumes/Data" }
    }

    private func canManage(_ device: Device) -> Bool {
        isExternal(device)
            && store.busy[device.id] == nil
            && device.volumes.allSatisfy { store.busy[$0.id] == nil }
            && store.jobs.allSatisfy { $0.run.snapshot().finished }
    }

    private func usage(_ device: Device) -> Int64? {
        guard device.connected else { return nil }
        if let used = device.usedOverride { return used }
        // APFS volumes can report allocation from the same container. Keep it at volume level.
        guard device.volumes.allSatisfy({ $0.container == nil }) else { return nil }
        return device.used
    }

    private func healthBadge(_ health: DriveMenuHealth) -> some View {
        tag(health.title, color: health.color)
    }

    private func tag(_ text: String, color: Color = .secondary) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            .foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 3)
            .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 4))
    }

    private func iconButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).accessibilityLabel(title) }
            .buttonStyle(.borderless).help(title)
    }
}

private enum DriveMenuHealth {
    case attention, unknown, passed, unavailable, offline

    init(_ device: Device) {
        let smart = device.smart ?? []
        if !device.connected { self = .offline }
        else if !device.alerts.isEmpty || device.bays.contains(where: { !$0.ok })
                    || smart.contains(where: { $0.verdict == "failed" }) { self = .attention }
        else if smart.isEmpty { self = .unavailable }
        else if smart.count < device.disks.count || smart.contains(where: { $0.verdict != "passed" }) { self = .unknown }
        else { self = .passed }
    }

    var title: String {
        switch self {
        case .attention: "Attention"
        case .unknown: "SMART Unknown"
        case .passed: "SMART Passed"
        case .unavailable: "No SMART data"
        case .offline: "Disconnected"
        }
    }

    var color: Color {
        switch self {
        case .attention: Palette.bad
        case .unknown: Palette.warn
        case .passed: Palette.ok
        case .unavailable, .offline: .secondary
        }
    }
}
