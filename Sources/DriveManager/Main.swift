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
        DriveManagerApp.main()
    }
}

enum Layout: String, CaseIterable, Identifiable { case rack = "Rack", wiring = "Wiring", wall = "Wall"; var id: String { rawValue } }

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
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.bg)
        }
        .inspector(isPresented: Binding(get: { selected != nil }, set: { if !$0 { store.selection = nil } })) {
            if let d = selected { DetailPanel(device: d).inspectorColumnWidth(min: 300, ideal: 360, max: 480) }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $layout) { ForEach(Layout.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            }
            ToolbarItem {
                Picker("Colour by", selection: $lens) { ForEach(Lens.allCases) { Text("Colour by: " + $0.rawValue).tag($0) } }
            }
            ToolbarItem {
                Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }.help("Rescan now. Updated \(store.inventory.scannedAt.formatted(date: .omitted, time: .standard))")
            }
        }
    }
}
