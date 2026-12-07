import AppKit
import SwiftUI

func clampZoom(_ z: Double) -> Double { min(2.5, max(0.4, z)) }

/// Gives its one child a scaled size, so a zoomed view scrolls and reflows as if it were that size.
private struct ScaledLayout: SwiftUI.Layout {
    var scale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let natural = view.sizeThatFits(ProposedViewSize(width: proposal.width.map { $0 / scale }, height: proposal.height.map { $0 / scale }))
        return CGSize(width: natural.width * scale, height: natural.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width / scale, height: bounds.height / scale))
    }
}

/// A scroll view that zooms with a trackpad pinch, the corner buttons, or ⌘+ ⌘− ⌘0. Each view
/// remembers its own zoom under `name`.
struct ZoomScroll<Content: View>: View {
    @AppStorage private var zoom: Double
    @GestureState private var pinch = 1.0
    private let axes: Axis.Set
    private let content: Content

    /// A vertical-only view fits its content to the width at 100% and below. Zoomed in, the content
    /// keeps that width and is magnified, and the view scrolls sideways to reach all of it.
    init(_ name: String, _ axes: Axis.Set = .vertical, @ViewBuilder content: () -> Content) {
        _zoom = AppStorage(wrappedValue: 1, "zoom." + name)
        self.axes = axes
        self.content = content()
    }

    var body: some View {
        let scale = clampZoom(zoom * pinch)
        GeometryReader { viewport in
            let magnified = scale > 1 && !axes.contains(.horizontal)
            ScrollView(magnified ? [.horizontal, .vertical] : axes) {
                ScaledLayout(scale: scale) {
                    content.frame(width: magnified ? viewport.size.width : nil).scaleEffect(scale, anchor: .topLeading)
                }
            }
        }
        .gesture(MagnifyGesture()
            .updating($pinch) { value, state, _ in state = Double(value.magnification) }
            .onEnded { value in zoom = clampZoom(zoom * Double(value.magnification)) })
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 2) {
                Button { zoom = clampZoom(zoom / 1.2) } label: { Image(systemName: "minus.magnifyingglass") }
                    .keyboardShortcut("-", modifiers: .command).help("Zoom out (⌘−)")
                Button { zoom = 1 } label: { Text("\(Int((scale * 100).rounded()))%").font(.system(size: 10, design: .monospaced)).frame(width: 38) }
                    .keyboardShortcut("0", modifiers: .command).help("Actual size (⌘0)")
                Button { zoom = clampZoom(zoom * 1.2) } label: { Image(systemName: "plus.magnifyingglass") }
                    .keyboardShortcut("=", modifiers: .command).help("Zoom in (⌘+)")
            }
            .buttonStyle(.borderless).foregroundStyle(Palette.dim)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Palette.panel.opacity(0.92), in: Capsule()).overlay(Capsule().stroke(Palette.line))
            .padding(12)
        }
    }
}

// MARK: Where the detail panel lives

enum DetailPlacement: String, CaseIterable, Identifiable {
    case right = "Right side", left = "Left side", window = "Floating window"
    var id: String { rawValue }
}

let detailWindowID = "drive-detail"

/// The panel for the selected drive or drives, with a bar to move or close it. Shown docked on
/// either side of the main window or in a window of its own that floats above the others.
struct DetailHost: View {
    @EnvironmentObject var store: Store
    @AppStorage("detailPlacement") private var placement = DetailPlacement.right

    var body: some View {
        let selected = store.allDevices.first { $0.id == store.selection }
        VStack(spacing: 0) {
            HStack {
                Menu {
                    Picker("Show details", selection: $placement) { ForEach(DetailPlacement.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.inline)
                } label: { Image(systemName: placement == .window ? "macwindow.on.rectangle" : placement == .left ? "sidebar.left" : "sidebar.right") }
                    .menuStyle(.borderlessButton).fixedSize().help("Dock the details on the left or right, or pop them out into a floating window")
                Spacer()
                Button { store.selection = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(Palette.dim).help("Clear the selection")
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            if store.picked.count > 1 {
                BulkPanel(devices: store.pickedDevices)
            } else if let d = selected {
                DetailPanel(device: d).id(d.id)
            } else {
                Text("Select a drive to see its details.").font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Palette.panel)
    }
}

/// Keeps the window it sits in above ordinary windows.
struct FloatingWindow: NSViewRepresentable {
    private final class Marker: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.level = .floating
        }
    }
    func makeNSView(context: Context) -> NSView { Marker() }
    func updateNSView(_ view: NSView, context: Context) {}
}
