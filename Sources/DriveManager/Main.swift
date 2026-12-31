import Sparkle
import AppKit
import DriveLink
import SwiftUI

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--dump") {
            if CommandLine.arguments.contains("--raw") {
                for d in HardwareScanner.rawDisks() {
                    print("== \(d.bsd) \(d.mediaName)")
                    for a in d.ancestors { print("   \(a.cls) [\(a.name)]") }
                }
            }
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(data: try! e.encode(Scanner.scan()), encoding: .utf8)!)
            return
        }
        if CommandLine.arguments.contains("--usb-links") {
            // DriveManager --usb-links: what each USB device is linked at and supports, then any drive held back
            UsbCapability.report().forEach { print($0) }
            for (port, nodes) in Thunderbolt.scan().sorted(by: { $0.key < $1.key }) {
                for n in nodes { print("Thunderbolt port \(port): \(n.link.name) linked at \(fmtLink(n.link.linkBps) ?? "?"), both ends support \(fmtLink(n.link.maxBps) ?? "not stated")") }
            }
            for d in Scanner.scan() { if let f = LinkAdvisor.finding(for: d) { print("▲ \(d.model): \(f.title). \(f.advice)") } }
            return
        }
        if CommandLine.arguments.contains("--drivelog") {
            // DriveManager --drivelog: print the drive report for what is in the docks now (saves nothing)
            var log: [String: DriveRecord] = [:]
            _ = DriveLog.record(Scanner.scan(forceSmart: true), name: { $0.model }, into: &log)
            print(DriveLog.report(log.values.sorted { $0.model < $1.model }))
            return
        }
        if CommandLine.arguments.contains("--network-helper") {
            // DriveManager --network-helper: the root helper that carries out network changes.
            // launchd starts it after `--network-helper-setup`. With --rehearse <folder> it serves a
            // pretend Mac kept in that folder instead, as any user, and changes nothing real.
            let rehearsal = CommandLine.arguments.firstIndex(of: "--rehearse").flatMap { CommandLine.arguments.count > $0 + 1 ? CommandLine.arguments[$0 + 1] : nil }
            guard NetHelper.start(rehearsal: rehearsal) else { exit(1) }
            dispatchMain()
        }
        if let i = CommandLine.arguments.firstIndex(of: "--network-helper-setup") {
            // sudo DriveManager --network-helper-setup [<user id>]: the one-time administrator step
            // that lets Drive Manager change network settings
            let owner = (CommandLine.arguments.count > i + 1 ? uid_t(CommandLine.arguments[i + 1]) : nil)
                ?? ProcessInfo.processInfo.environment["SUDO_UID"].flatMap { uid_t($0) }
            exit(NetHelper.setUp(owner: owner) ? 0 : 1)
        }
        // sudo DriveManager --network-helper-remove: undoes --network-helper-setup
        if CommandLine.arguments.contains("--network-helper-remove") { exit(NetHelper.removeCompletely() ? 0 : 1) }
        // DriveManager --network-plan <words>: what a network change would run. Changes nothing.
        if CommandLine.arguments.contains("--network-plan") { exit(NetChangeCLI.plan() ? 0 : 1) }
        // DriveManager --network-apply <words> [--seconds n]: makes the change through the helper
        // and undoes it unless "keep" is typed in time
        if CommandLine.arguments.contains("--network-apply") { exit(NetChangeCLI.apply() ? 0 : 1) }
        // DriveManager --network-keep, --network-revert, --network-status: keep or undo the waiting
        // change (revert with nothing waiting undoes the last kept one), or show where things stand
        if CommandLine.arguments.contains("--network-keep") { exit(NetChangeCLI.keep() ? 0 : 1) }
        if CommandLine.arguments.contains("--network-revert") { exit(NetChangeCLI.revert() ? 0 : 1) }
        if CommandLine.arguments.contains("--network-status") { exit(NetChangeCLI.status() ? 0 : 1) }
        // DriveManager --network-allow-paired on|off: whether paired Macs may ask this Mac for changes
        if CommandLine.arguments.contains("--network-allow-paired") { exit(NetChangeCLI.allowPaired() ? 0 : 1) }
        // DriveManager --network-change-selftest: rehearses apply, keep and undo on a pretend Mac
        if CommandLine.arguments.contains("--network-change-selftest") { exit(NetChangeCLI.selfTest() ? 0 : 1) }
        if let i = CommandLine.arguments.firstIndex(of: "--network-log") {
            // DriveManager --network-log [seconds]: prints connections and listening ports as they
            // come and go, sampled every 3 seconds, for that long (60 seconds unless given)
            let seconds = (CommandLine.arguments.count > i + 1 ? Double(CommandLine.arguments[i + 1]) : nil) ?? 60
            let end = Date().addingTimeInterval(seconds)
            var last = NetworkActivityScanner.sample(), next = 1
            while Date() < end {
                Thread.sleep(forTimeInterval: 3)
                let now = NetworkActivityScanner.sample()
                for e in NetworkActivityParse.events(from: last, to: now, next: next) {
                    print(e.at.formatted(date: .omitted, time: .standard), e.app, "(\(e.pid))", e.kind.rawValue, e.text)
                    next += 1
                }
                last = now
            }
            return
        }
        if CommandLine.arguments.contains("--network-apps") {
            // DriveManager --network-apps [--json]: which programs listen and connect, as text
            let found = NetworkActivityScanner.sample()
            if CommandLine.arguments.contains("--json") {
                let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
                print(String(data: try! e.encode(found), encoding: .utf8)!)
            } else { print(NetworkActivityScanner.report(found)) }
            return
        }
        if CommandLine.arguments.contains("--network") {
            // DriveManager --network [--json]: what the Network tab reads, as text (changes nothing)
            let found = NetworkScanner.scan()
            if CommandLine.arguments.contains("--json") {
                let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
                print(String(data: try! e.encode(found), encoding: .utf8)!)
            } else { print(NetworkScanner.report(found)) }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--network-sample"), CommandLine.arguments.count > i + 1 {
            // DriveManager --network-sample <png> [live] [apps|lan|change|changebar]: draws the Network tab's map, its
            // Apps list when "apps" follows or its LAN map when "lan" does, with a made-up network, or with this Mac's own when
            // "live" follows. For screenshots and CI.
            let extra = CommandLine.arguments[(i + 2)...]
            let live = extra.contains("live")
            if extra.contains("change") || extra.contains("changebar") {
                // "change": the sheet that changes a setting; "changebar": the countdown bar
                exit(MainActor.assumeIsolated { NetworkChangeSamples.write(to: CommandLine.arguments[i + 1], bar: extra.contains("changebar")) } ? 0 : 1)
            }
            exit(MainActor.assumeIsolated {
                let content: AnyView = extra.contains("lan")
                    ? AnyView(NetworkLanMap(machines: LanMachine.sample))
                    : extra.contains("apps")
                    ? AnyView(NetworkAppsList(activity: live ? NetworkActivityScanner.sample() : .sample).padding(24).frame(width: 980))
                    : AnyView(NetworkGraph(snapshot: live ? NetworkScanner.scan() : .sample, selection: .constant(nil)))
                let r = ImageRenderer(content: content.background(Palette.bg).environment(\.colorScheme, .dark))
                r.scale = 2
                guard let img = r.nsImage, let t = img.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]),
                      (try? png.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))) != nil else { return Int32(1) }
                return 0
            })
        }
        if let i = CommandLine.arguments.firstIndex(of: "--icons"), CommandLine.arguments.count > i + 1 {
            // DriveManager --icons <png>: draws the generic icons to one image, to check them without the window
            MainActor.assumeIsolated {
                let all: [GenericIcon] = [.hdd, .nvme, .sataSSD, .stick, .ilok, .elicenser]
                let r = ImageRenderer(content: HStack(spacing: 12) { ForEach(0..<all.count, id: \.self) { GenericIconView(icon: all[$0]).frame(width: 120, height: 120).background(.white) } }.padding(12).background(Color.gray))
                r.scale = 2
                if let img = r.nsImage, let t = img.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
                }
                print("dongles:", Dongle.scan().map(\.name))
                for d in Scanner.scan() { print(d.model, "->", GenericIcon.of(d), Artwork.image(model: d.model, nickname: "") == nil ? "(drawn)" : "(photo)") }
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--finder-icon-samples"), CommandLine.arguments.count > i + 1 {
            // DriveManager --finder-icon-samples <folder>: draws sample Finder icons there, to look at
            exit(MainActor.assumeIsolated { FinderIconSamples.write(to: CommandLine.arguments[i + 1]) } ? 0 : 1)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--startup-icon-setup") {
            // sudo DriveManager --startup-icon-setup [<user id>]: the one-time administrator step
            // that lets Drive Manager keep the startup volume's Finder icon up to date
            let owner = (CommandLine.arguments.count > i + 1 ? uid_t(CommandLine.arguments[i + 1]) : nil)
                ?? ProcessInfo.processInfo.environment["SUDO_UID"].flatMap { uid_t($0) }
            exit(MainActor.assumeIsolated { FinderIconStartup.setUp(owner: owner) } ? 0 : 1)
        }
        if CommandLine.arguments.contains("--startup-icon-remove") {
            // sudo DriveManager --startup-icon-remove: undoes --startup-icon-setup
            exit(MainActor.assumeIsolated { FinderIconStartup.removeCompletely() } ? 0 : 1)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--finder-icon-startup-test"), CommandLine.arguments.count > i + 1 {
            // DriveManager --finder-icon-startup-test <folder> [screenshot]: after the setup above,
            // writes, updates and takes off the startup volume's icon. For CI machines.
            let screenshot = CommandLine.arguments.count > i + 2 && CommandLine.arguments[i + 2] == "screenshot"
            exit(MainActor.assumeIsolated { FinderIconSamples.startupTest(directory: CommandLine.arguments[i + 1], screenshot: screenshot) } ? 0 : 1)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--icon-of"), CommandLine.arguments.count > i + 2 {
            // DriveManager --icon-of <path> <png>: saves the icon macOS shows for a file or volume
            exit(MainActor.assumeIsolated { FinderIconSamples.writeIcon(of: CommandLine.arguments[i + 1], to: CommandLine.arguments[i + 2]) } ? 0 : 1)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--finder-icon-test"), CommandLine.arguments.count > i + 1 {
            // DriveManager --finder-icon-test <scratch volume> [<copy of the icon file>]: sets, updates
            // and removes an icon on a volume made for the test. Replaces any icon that volume has.
            let keep = CommandLine.arguments.count > i + 2 ? CommandLine.arguments[i + 2] : nil
            exit(MainActor.assumeIsolated { FinderIconSamples.selfTest(mount: CommandLine.arguments[i + 1], keep: keep) } ? 0 : 1)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--speedtest"), CommandLine.arguments.count > i + 1 {
            // DriveManager --speedtest <folder on the drive>
            do {
                let r = try Benchmark.run(directory: CommandLine.arguments[i + 1]) { _, _ in }
                print(String(format: "write %.0f MB/s, read %.0f MB/s", r.writeMBs, r.readMBs)); exit(0)
            } catch { print(error.localizedDescription); exit(1) }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--copy") {
            // DriveManager --copy [--no-verify] [--overwrite] <source>... <destination folder>
            var o = CopyOptions()
            var paths = Array(CommandLine.arguments[(i + 1)...])
            if paths.contains("--no-verify") { o.verify = false }
            if paths.contains("--overwrite") { o.overwriteChanged = true }
            paths.removeAll { $0.hasPrefix("--") }
            guard paths.count >= 2 else { print("usage: --copy <source>... <destination folder>"); exit(2) }
            let run = CopyRun(sources: paths.dropLast().map { URL(fileURLWithPath: $0) }, dest: URL(fileURLWithPath: paths.last!), options: o)
            let t = Date()
            run.run()
            let s = run.snapshot()
            for x in s.issues { print(x.warning ? "warning:" : "error:", x.path, "-", x.message) }
            let secs = max(0.001, Date().timeIntervalSince(t))
            print("\(s.phase): \(s.doneFiles)/\(s.totalFiles) files, \(s.skipped) skipped, \(s.cloned) cloned, \(fmtBytes(s.doneBytes)) in \(String(format: "%.1f", secs)) s (\(String(format: "%.0f", Double(s.doneBytes) / 1e6 / secs)) MB/s). Log: \(run.logURL.path)")
            exit(s.errors > 0 || s.phase == "Refused" ? 1 : 0)
        }
        DriveManagerApp.main()
    }
}

enum Layout: String, CaseIterable, Identifiable { case rack = "Rack", wiring = "Wiring", wall = "Wall", drives = "Drives", copy = "Copy", network = "Network"; var id: String { rawValue } }

let driveManagerWindowID = "drive-manager"

final class DriveManagerAppDelegate: NSObject, NSApplicationDelegate {
    /// Closing the last window: stay in the menu bar (Dock icon optional) or quit (see MenuBarMode.swift).
    static let menuBarMode = MenuBarMode(appName: "Drive Manager", keyPrefix: "drivemanager.mac", menuBarKey: "showMenuBarMonitor")

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.menuBarMode.start()
    }

    /// Holds a restart or shutdown while paired Macs let go of this Mac's shares (Leaving.swift).
    /// Returns false when there is nothing to wait for; otherwise calls `proceed` when done.
    @MainActor static var holdPowerOff: (@MainActor (_ why: String, _ proceed: @escaping @MainActor () -> Void) -> Bool)?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let why = PowerOff.reason(), let hold = Self.holdPowerOff,
              hold(why, { sender.reply(toApplicationShouldTerminate: true) }) else { return .terminateNow }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        Self.menuBarMode.lastWindowClosed()
    }
}

struct DriveManagerApp: App {
    private let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    @NSApplicationDelegateAdaptor(DriveManagerAppDelegate.self) private var appDelegate
    @AppStorage("showMenuBarMonitor") private var showMenuBarMonitor = true
    @AppStorage("openKeyApps") private var openKeyApps = true
    @StateObject private var store: Store
    @StateObject private var remote: RemoteCoordinator
    init() {
        let store = Store()
        _store = StateObject(wrappedValue: store)
        _remote = StateObject(wrappedValue: RemoteCoordinator(store: store))
        UserDefaults.standard.register(defaults: ["showMenuBarMonitor": true, "openKeyApps": true])
        DriveManagerAppDelegate.holdPowerOff = { [weak store] why, proceed in
            guard let store else { return false }
            if let now = store.leaving, !now.done {
                // Ask Now is still waiting for answers: wait with it, no longer than a restart may be held.
                let limit = min(now.ends, Date().addingTimeInterval(TimeInterval(PowerOff.systemWait)))
                Task { @MainActor in
                    while store.leaving?.done == false, Date() < limit { try? await Task.sleep(for: .milliseconds(250)) }
                    proceed()
                }
                return true
            }
            // A notice sent by hand in the last few minutes already did the asking.
            let asked = store.leaving.map { $0.ends.addingTimeInterval(300) > Date() } ?? false
            guard store.asksBeforePowerOff, !asked, !(store.remoteClients?().isEmpty ?? true) else { return false }
            Task { @MainActor in
                await store.askClientsToLetGo(why: why, seconds: PowerOff.systemWait)
                proceed()
            }
            return true
        }
        NSApplication.shared.setActivationPolicy(.regular)
    }
    var body: some Scene {
        Window("Drive Manager", id: driveManagerWindowID) {
            ContentView().environmentObject(store).preferredColorScheme(.dark).frame(minWidth: 760, minHeight: 480)
        }

        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkForUpdates(nil) }
            }
            CommandGroup(after: .appSettings) {
                Menu("When the Last Window Closes") {
                    MenuIconPicker()
                    CloseBehaviorControls(store: DriveManagerAppDelegate.menuBarMode.store, inMenu: true)
                }
                .disabled(!showMenuBarMonitor)
            }
        }

        Window("Drive Details", id: detailWindowID) {
            DetailHost().environmentObject(store).preferredColorScheme(.dark)
                .frame(minWidth: 320, minHeight: 400).background(FloatingWindow())
        }
        .defaultSize(width: 380, height: 720)
        .windowResizability(.contentMinSize)

        Settings {
            TabView {
                Form {
                    Toggle("Keep Drive Manager in the menu bar", isOn: $showMenuBarMonitor)
                    Text("Close the main window and continue monitoring drives from the menu bar.")
                        .foregroundStyle(.secondary)
                    if showMenuBarMonitor {
                        CloseBehaviorControls(store: DriveManagerAppDelegate.menuBarMode.store)
                    } else {
                        Text("With the menu bar item off, closing the last window quits Drive Manager.")
                            .foregroundStyle(.secondary)
                    }
                    Toggle("Open a licence key's app when the key is plugged in", isOn: $openKeyApps)
                    Text("iLok License Manager, eLicenser Control Center and CodeMeter Control Center, when installed. Keys already plugged in when Drive Manager starts do not open anything.")
                        .foregroundStyle(.secondary)
                }
                .padding(24)
                .tabItem { Label("General", systemImage: "gearshape") }
                MountSettingsView().environmentObject(store)
                    .tabItem { Label("Mounting", systemImage: "externaldrive.connected.to.line.below") }
                RemoteSettingsView(appName: "Drive Manager", hosting: remote.hosting, machines: remote.machines)
                    .tabItem { Label("Other Macs", systemImage: "network") }
            }
            .frame(width: 520, height: 520)
        }

        MenuBarExtra(isInserted: $showMenuBarMonitor) {
            DriveMenu().environmentObject(store)
        } label: {
            DriveMenuLabel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismissWindow) private var dismissWindow
    @AppStorage("showMenuBarMonitor") private var showMenuBarMonitor = true
    @AppStorage("layout") private var layout = Layout.rack
    @AppStorage("lens") private var lens = Lens.role
    @AppStorage("showDiskImages") private var showDiskImages = false
    @AppStorage("detailPlacement") private var placement = DetailPlacement.right
    @Environment(\.openWindow) private var openWindow
    @State private var confirmTestAll = false

    var body: some View {
        // Details belong to the views that show drives; the Drives log and Copy tabs get the full width.
        let showDetail = store.selection != nil && [Layout.rack, .wiring, .wall].contains(layout)
        HStack(spacing: 0) {
            if showDetail && placement == .left {
                DetailHost().frame(width: 360)
                Divider()
            }
            content
        }
        .inspector(isPresented: Binding(get: { showDetail && placement == .right }, set: { if !$0 && showDetail && placement == .right { store.selection = nil } })) {
            DetailHost().inspectorColumnWidth(min: 300, ideal: 360, max: 480)
        }
        .onChange(of: store.selection) { _, now in if now != nil && placement == .window { openWindow(id: detailWindowID) } }
        .onChange(of: placement) { _, now in
            if now != .window { dismissWindow(id: detailWindowID) } else if store.selection != nil { openWindow(id: detailWindowID) }
        }
        .searchable(text: $store.search, prompt: "Name, tag or volume")
        .alert("Drive Manager", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) { Button("OK") {} } message: { Text(store.message ?? "") }
        .confirmationDialog("Speed test \(store.speedTestPlan.run.count) drives?", isPresented: $confirmTestAll) {
            Button("Test \(store.speedTestPlan.run.count) drives") { store.speedTestAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            let p = store.speedTestPlan
            Text("Writes and reads back a 2 GB temporary file on each drive, one at a time, then deletes it.\n\nTesting: " + p.run.map { store.name($0) }.joined(separator: ", ")
                 + (p.skip.isEmpty ? "" : "\n\nSkipping: " + p.skip.map { "\(store.name($0.0)) (\($0.1))" }.joined(separator: "; ")))
        }
        .toolbar {
            if showMenuBarMonitor {
                ToolbarItem {
                    Button {
                        DriveManagerAppDelegate.menuBarMode.closeToMenuBar()
                        dismissWindow(id: driveManagerWindowID)
                    } label: {
                        Label("Close to Menu Bar", systemImage: "xmark")
                    }
                }
            }
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $layout) { ForEach(Layout.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            }
            if !store.remote.isEmpty {
                ToolbarItem {
                    Picker("Mac", selection: $store.machineFilter) {
                        Text("All Macs").tag("all")
                        Text("This Mac").tag("local")
                        ForEach(store.remote) { Text($0.name).tag($0.id) }
                    }
                    .help("Show drives on every paired Mac, this Mac, or one Mac")
                }
            }
            ToolbarItem {
                Menu {
                    Toggle("Ignored drives (\(store.ignoredCount))", isOn: $store.showIgnored)
                    Toggle("Mounted disk images", isOn: $showDiskImages)
                } label: { Label("Show", systemImage: "eye") }
                .help("Choose whether ignored drives and mounted disk images are listed")
                .onChange(of: showDiskImages) { store.refresh() }
            }
            ToolbarItem {
                Picker("Colour by", selection: $lens) { ForEach(Lens.allCases) { Text("Colour by: " + $0.rawValue).tag($0) } }
            }
            ToolbarItem {
                Button { store.refreshAll() } label: { Label("Refresh all", systemImage: "arrow.clockwise").labelStyle(.titleAndIcon) }
                    .disabled(store.loading)
                    .keyboardShortcut("r")
                    .help("Rescan every drive, volume, SMART and Drobo status. Updated \(store.inventory.scannedAt.formatted(date: .omitted, time: .standard))")
            }
            ToolbarItem {
                if store.testingAll {
                    Button { store.cancelSpeedTestAll() } label: { Label("Stop tests", systemImage: "stop.fill").labelStyle(.titleAndIcon) }
                        .help("Finish the drive being tested, then stop")
                } else {
                    Button { confirmTestAll = true } label: { Label("Speed test all", systemImage: "speedometer").labelStyle(.titleAndIcon) }
                        .disabled(store.speedTestPlan.run.isEmpty)
                        .help("Test every healthy, plugged-in drive, one at a time")
                }
            }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            if let b = store.banner {
                Text(b).font(.system(size: 14, weight: .bold, design: .monospaced)).foregroundStyle(.black)
                    .frame(maxWidth: .infinity).padding(8).background(Palette.warn)
                    .onTapGesture { store.banner = nil }
                    .task(id: b) { try? await Task.sleep(for: .seconds(12)); store.banner = nil }
            }
            ForEach(store.remote.filter { $0.status != nil && ["all", $0.id].contains(store.machineFilter) }) { group in
                Text("\(group.name): \(group.status ?? "")").font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.dim)
                    .frame(maxWidth: .infinity).padding(6).background(Palette.panel2)
            }
            Group {
                if store.loading && layout != .network { ProgressView("Reading drives…").frame(maxWidth: .infinity, maxHeight: .infinity) } else {
                    switch layout {
                    case .rack: RackView(lens: lens)
                    case .wiring: WiringView(lens: lens)
                    case .wall: WallView(lens: lens)
                    case .drives: DriveLogView()
                    case .copy: CopyView()
                    case .network: NetworkView()
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.bg)
            if !store.inventory.dongles.isEmpty && layout != .copy && layout != .drives && layout != .network { DongleStrip(dongles: store.inventory.dongles) }
        }
    }

}
