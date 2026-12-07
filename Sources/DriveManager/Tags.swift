import SwiftUI

private let tagFont = Font.system(size: 10, design: .monospaced)

/// One tag, drawn as a pill. With `remove` it carries a small × button.
struct TagPill: View {
    var tag: String
    var remove: (() -> Void)?
    var body: some View {
        HStack(spacing: 3) {
            Text("#" + tag).lineLimit(1)
            if let remove {
                Button(action: remove) { Image(systemName: "xmark").font(.system(size: 7, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(Palette.dim).help("Remove \(tag)")
            }
        }
        .font(tagFont).foregroundStyle(Palette.blue)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Palette.line, in: Capsule())
    }
}

/// The tags of a drive and its volumes, on one line under its name.
struct TagLine: View {
    @EnvironmentObject var store: Store
    var device: Device
    var body: some View {
        let tags = (store.note(device).tags ?? []) + device.volumes.flatMap { store.volumeTags($0) }
        HStack(spacing: 4) {
            if let b = store.busy[device.id] { Text(b).font(tagFont).foregroundStyle(Palette.warn) }
            ForEach(Array(Set(tags)).sorted(), id: \.self) { TagPill(tag: $0) }
        }.lineLimit(1)
    }
}

/// Lays views out left to right and wraps to a new row when the width runs out.
struct FlowLayout: SwiftUI.Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let placed = place(subviews, width: bounds.width)
        for (i, frame) in placed.frames.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            var size = s.sizeThatFits(.unspecified)
            if width.isFinite { size.width = min(size.width, width) }
            if x > 0 && x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (frames, CGSize(width: widest, height: y + rowHeight))
    }
}

/// Tags as pills, with a field that adds one on Return or a comma and offers the tags already in
/// use. Nothing typed is kept from one drive to the next: the field only ever holds the tag being
/// typed, and every change is saved straight away.
struct TagEditor: View {
    @EnvironmentObject var store: Store
    var prompt: String
    var tags: [String]
    var save: ([String]) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var suggestions: [String] {
        focused ? tagSuggestions(for: draft, known: store.knownTags, excluding: tags) : []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FlowLayout(spacing: 4) {
                ForEach(tags, id: \.self) { t in TagPill(tag: t) { save(tags.filter { $0 != t }) } }
                TextField(tags.isEmpty ? prompt : "Add a tag", text: $draft)
                    .textFieldStyle(.plain).font(.system(size: 11, design: .monospaced))
                    .frame(width: tags.isEmpty ? 220 : 90)
                    .focused($focused)
                    .onSubmit { commit(); focused = true }
                    .onChange(of: draft) { _, new in if new.contains(",") { commit() } }
                    .onKeyPress(.tab) {
                        guard !draft.isEmpty, let first = suggestions.first else { return .ignored }
                        add(first); return .handled
                    }
                    .onKeyPress(.delete) {
                        guard draft.isEmpty, !tags.isEmpty else { return .ignored }
                        save(Array(tags.dropLast())); return .handled
                    }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(focused ? Palette.blue : Palette.line))
            .contentShape(Rectangle()).onTapGesture { focused = true }
            if !suggestions.isEmpty {
                FlowLayout(spacing: 4) {
                    ForEach(suggestions, id: \.self) { s in
                        Button { add(s) } label: {
                            Text("+ " + s).font(tagFont).foregroundStyle(Palette.dim)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .overlay(Capsule().stroke(Palette.line))
                        }.buttonStyle(.plain).help("Add the tag \(s)")
                    }
                }
            }
        }
        .onChange(of: focused) { _, now in if !now { commit() } }
    }

    private func add(_ tag: String) {
        draft = ""
        let next = addingTags(tag, to: tags)
        if next != tags { save(next) }
    }

    /// Turns what is typed into tags and empties the field.
    private func commit() {
        let typed = draft
        draft = ""
        let next = addingTags(typed, to: tags)
        if next != tags { save(next) }
    }
}
