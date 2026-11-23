import SwiftUI
import AppKit

/// One running or finished copy, polled a few times a second for the UI.
@MainActor
final class CopyJob: ObservableObject, Identifiable {
    let id = UUID()
    let run: CopyRun
    let started = Date()
    @Published var stats = CopyStats()
    @Published var rate: Double = 0        // MB/s, smoothed
    private var lastBytes: Int64 = 0
    private var timer: Timer?

    init(sources: [URL], dest: URL, options: CopyOptions) {
        run = CopyRun(sources: sources, dest: dest, options: options)
        let r = run
        Task.detached(priority: .userInitiated) { r.run() }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
    }

    private func tick() {
        let s = run.snapshot()
        let now = Double(s.doneBytes - lastBytes) / 1e6 / 0.5
        rate = s.finished ? rate : rate * 0.6 + now * 0.4
        lastBytes = s.doneBytes
        stats = s
        if s.finished { timer?.invalidate() }
    }
}

struct CopyView: View {
    @EnvironmentObject var store: Store
    @State private var sources: [URL] = []
    @State private var dest: URL?
    @State private var options = CopyOptions()
    @State private var confirm = false

    private var blocker: String? {
        guard let dest else { return sources.isEmpty ? "Add what to copy, then pick where it goes." : "Pick a destination folder." }
        return CopyRun.validate(sources: sources, dest: dest)
    }

    /// Things worth a second look before starting. None of them stop the copy.
    private var warnings: [String] {
        guard let dest, let (dd, dv) = store.locate(dest.path) else { return [] }
        var w: [String] = []
        let n = store.note(dd)
        if !dd.alerts.isEmpty || dd.bays.contains(where: { !$0.ok }) || n.role == .retire { w.append("\(store.name(dd)) is flagged as failing or to be retired.") }
        if dv.fs == "exFAT" || dv.fs == "FAT" { w.append("\(dv.name) is \(dv.fs): it can't keep permissions, links or extended attributes.") }
        for s in sources {
            if let (sd, sv) = store.locate(s.path) {
                if sv.id == dv.id { w.append("\(s.lastPathComponent) is on the same volume: this makes an instant clone, not a second copy.") }
                else if sd.id == dd.id { w.append("\(s.lastPathComponent) is on the same physical drive: this is not a backup.") }
                else if let a = sd.route.dropFirst().first, let b = dd.route.dropFirst().first, a.id == b.id { w.append("\(store.name(sd)) and \(store.name(dd)) share \(a.name), so the copy will be slower.") }
            }
        }
        return Array(Set(w)).sorted()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("COPY AND VERIFY").font(.system(size: 12, weight: .bold, design: .monospaced)).kerning(1.2).foregroundStyle(Palette.dim)
                    HStack(alignment: .top, spacing: 14) {
                        box("FROM") {
                            ForEach(sources, id: \.self) { s in
                                HStack { pathLabel(s); Spacer(); Button { sources.removeAll { $0 == s } } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain) }
                            }
                            Button("Add files or folders…") { pick(multiple: true, files: true) { sources.append(contentsOf: $0.filter { !sources.contains($0) }) } }
                        }
                        Image(systemName: "arrow.right").font(.title).foregroundStyle(Palette.dim).padding(.top, 30)
                        box("INTO") {
                            if let dest { pathLabel(dest) }
                            Button(dest == nil ? "Choose folder…" : "Change…") { pick(multiple: false, files: false) { dest = $0.first } }
                        }
                    }
                    if let dest, blocker == nil {
                        ForEach(sources, id: \.self) { s in
                            Text("will create  \(dest.appendingPathComponent(s.lastPathComponent).path)").font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.dim)
                        }
                    }
                    HStack(spacing: 18) {
                        Toggle("Verify by reading back", isOn: $options.verify)
                        Toggle("Skip files already there", isOn: $options.skipIdentical)
                        Toggle("Replace files that differ", isOn: $options.overwriteChanged)
                        Stepper("Streams: \(options.workers)", value: $options.workers, in: 1...8)
                    }.font(.system(size: 12))
                    ForEach(warnings, id: \.self) { Text("△ " + $0).font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.warn) }
                    HStack {
                        Button("Start copy") { if warnings.isEmpty { start() } else { confirm = true } }.keyboardShortcut(.defaultAction).disabled(blocker != nil)
                        Text(blocker ?? "Sources are only read. Nothing is ever deleted.").font(.system(size: 12, design: .monospaced)).foregroundStyle(blocker == nil ? Palette.dim : Palette.warn)
                    }
                }
                .padding(16).background(Palette.panel, in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.line))
                .confirmationDialog("Start this copy?", isPresented: $confirm) { Button("Start anyway") { start() } } message: { Text(warnings.joined(separator: "\n")) }

                ForEach(store.jobs) { JobCard(job: $0) }
            }.padding(20).frame(maxWidth: 1100).frame(maxWidth: .infinity)
        }
    }

    private func start() {
        guard let dest else { return }
        store.startCopy(sources: sources, dest: dest, options: options)
        sources = []
    }

    private func pathLabel(_ u: URL) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(u.lastPathComponent).font(.system(size: 13, weight: .bold, design: .monospaced))
            Text((store.locate(u.path).map { "\(store.name($0.0)) · \($0.1.name) · " } ?? "") + u.deletingLastPathComponent().path).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.dim).lineLimit(1).truncationMode(.middle)
        }
    }

    private func box(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 10, weight: .bold, design: .monospaced)).kerning(1.2).foregroundStyle(Palette.dim)
            content()
        }
        .padding(12).frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
        .background(Palette.panel2, in: RoundedRectangle(cornerRadius: 6))
    }

    private func pick(multiple: Bool, files: Bool, _ done: @escaping ([URL]) -> Void) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = files; p.allowsMultipleSelection = multiple; p.canCreateDirectories = !files
        p.directoryURL = URL(fileURLWithPath: "/Volumes")
        if p.runModal() == .OK { done(p.urls) }
    }
}

private struct JobCard: View {
    @ObservedObject var job: CopyJob
    @State private var showIssues = false
    var body: some View {
        let s = job.stats
        let frac = s.totalBytes > 0 ? Double(s.doneBytes) / Double(s.totalBytes) : (s.finished ? 1 : 0)
        let color = !s.finished ? Palette.blue : s.errors > 0 || s.phase == "Refused" ? Palette.bad : s.phase == "Cancelled" ? Palette.warn : Palette.ok
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                LED(color: color)
                Text(job.run.sources.map(\.lastPathComponent).joined(separator: ", ")).font(.system(size: 14, weight: .heavy, design: .monospaced)).lineLimit(1)
                Image(systemName: "arrow.right").foregroundStyle(Palette.dim)
                Text(job.run.dest.path).font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.dim).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(s.phase.uppercased()).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(color)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.4))
                    RoundedRectangle(cornerRadius: 4).fill(color).frame(width: max(4, g.size.width * min(1, frac)))
                }
            }.frame(height: 10)
            HStack(spacing: 16) {
                Text("\(fmtBytes(s.doneBytes)) of \(fmtBytes(s.totalBytes))")
                Text("\(s.doneFiles) / \(s.totalFiles) files")
                if s.skipped > 0 { Text("\(s.skipped) already there") }
                if s.cloned > 0 { Text("\(s.cloned) cloned") }
                if !s.finished {
                    Text(String(format: "%.0f MB/s", job.rate)).foregroundStyle(Palette.ok)
                    if job.rate > 1 { Text("about " + eta(Double(s.totalBytes - s.doneBytes) / 1e6 / job.rate) + " left") }
                }
                Spacer()
                if !s.issues.isEmpty { Button("\(s.errors) errors, \(s.issues.count - s.errors) notes") { showIssues.toggle() }.buttonStyle(.link).foregroundStyle(s.errors > 0 ? Palette.bad : Palette.warn) }
                Button("Log") { NSWorkspace.shared.activateFileViewerSelecting([job.run.logURL]) }.buttonStyle(.link)
                if !s.finished { Button("Cancel") { job.run.cancel() } }
            }.font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.dim)
            if !s.finished, !s.current.isEmpty { Text(s.current).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.off).lineLimit(1).truncationMode(.head) }
            if showIssues {
                ForEach(s.issues.prefix(200)) { i in
                    Text("\(i.warning ? "△" : "▲") \(i.message)  \(i.path)").font(.system(size: 10, design: .monospaced)).foregroundStyle(i.warning ? Palette.warn : Palette.bad).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
                if s.issues.count > 200 { Text("…and \(s.issues.count - 200) more in the log").font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.dim) }
            }
        }
        .padding(14).background(Palette.panel, in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.line))
    }

    private func eta(_ seconds: Double) -> String {
        seconds > 5400 ? String(format: "%.1f h", seconds / 3600) : seconds > 90 ? String(format: "%.0f min", seconds / 60) : String(format: "%.0f s", seconds)
    }
}
