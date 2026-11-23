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

enum Layout: String, CaseIterable, Identifiable { case rack = "Rack", wiring = "Wiring", wall = "Wall", copy = "Copy"; var id: String { rawValue } }

struct DriveManagerApp: App {
    @StateObject private var store = Store()
    init() { NSApplication.shared.setActivationPolicy(.regular) }
    var body: some Scene {
        WindowGroup("Drive Manager") {
            ContentView().environmentObject(store).preferredColorScheme(.dark).frame(minWidth: 1000, minHeight: 640)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    @AppStorage("layout") private var layout = Layout.rack
    @AppStorage("lens") private var lens = Lens.role

    var body: some View {
        let selected = store.inventory.devices.first { $0.id == store.selection }
        VStack(spacing: 0) {
            if let b = store.banner {
                Text(b).font(.system(size: 14, weight: .bold, design: .monospaced)).foregroundStyle(.black)
                    .frame(maxWidth: .infinity).padding(8).background(Palette.warn)
                    .onTapGesture { store.banner = nil }
                    .task(id: b) { try? await Task.sleep(for: .seconds(12)); store.banner = nil }
            }
            Group {
                if store.loading { ProgressView("Reading drives…").frame(maxWidth: .infinity, maxHeight: .infinity) } else {
                    switch layout {
                    case .rack: RackView(lens: lens)
                    case .wiring: WiringView(lens: lens)
                    case .wall: WallView(lens: lens)
                    case .copy: CopyView()
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.bg)
        }
        .inspector(isPresented: Binding(get: { selected != nil }, set: { if !$0 { store.selection = nil } })) {
            if let d = selected { DetailPanel(device: d).inspectorColumnWidth(min: 300, ideal: 360, max: 480) }
        }
        .searchable(text: $store.search, prompt: "Name, tag or volume")
        .alert("Drive Manager", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) { Button("OK") {} } message: { Text(store.message ?? "") }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $layout) { ForEach(Layout.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            }
            ToolbarItem {
                Picker("Colour by", selection: $lens) { ForEach(Lens.allCases) { Text("Colour by: " + $0.rawValue).tag($0) } }
            }
            ToolbarItem {
                Button { store.refresh(forceSmart: true) } label: { Image(systemName: "arrow.clockwise") }.help("Rescan now. Updated \(store.inventory.scannedAt.formatted(date: .omitted, time: .standard))")
            }
        }
    }
}
