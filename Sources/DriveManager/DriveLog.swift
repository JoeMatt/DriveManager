import SwiftUI
import AppKit

/// A logbook of every bare drive that has sat in a dock: what it is, how healthy it was, and what
/// you decided to do with it. Filled in from SMART each scan; nothing here touches the drive.
enum Fate: String, Codable, CaseIterable, Identifiable {
    case undecided = "Undecided", keep = "Keep", archive = "Archive (cold copy)", wipe = "Wipe and reuse", repair = "Try to recover", chuck = "Chuck", gone = "Chucked"
    var id: String { rawValue }
}

struct DriveSnapshot: Codable, Hashable {
    var at: Date
    var hours: Int64, realloc: Int64, pending: Int64, uncorrectable: Int64, crc: Int64
}

struct DriveRecord: Codable, Hashable, Identifiable {
    var id: String                  // usbsmart driveId
    var model: String
    var firmware: String
    var capacity: Int64
    var firstSeen: Date
    var lastSeen: Date
    var lastDock: String
    var smart: SmartDisk
    var history: [DriveSnapshot] = []
    var label = ""                  // what you wrote on the sticker
    var notes = ""
    var fate = Fate.undecided

    var hours: Int64 { smart.num(9) & 0xFFFF_FFFF }
    var realloc: Int64 { smart.num(5) }
    var pending: Int64 { smart.num(197) }
    var uncorrectable: Int64 { max(smart.num(198), smart.num(187)) }
    var crc: Int64 { smart.num(199) }
    var temp: Int64 { smart.num(194) & 0xFF }
    var isSpinning: Bool { smart.attrs.contains { $0.id == 3 && ($0.raw ?? 0) > 0 } || smart.attrs.contains { $0.id == 10 } && !model.uppercased().contains("SSD") && !model.uppercased().contains("SOLID") }

    /// Shingled drives: fine for cold archive, poor in a NAS or RAID rebuild.
    var shingled: Bool {
        let m = model.uppercased()
        return ["ST8000DM004", "ST6000DM003", "ST4000DM004", "ST3000DM007", "ST2000DM008", "ST8000AS", "ST5000DM000", "ST5000AS"].contains(where: m.contains)
            || (m.hasPrefix("WDC WD") && m.contains("EFAX") && !m.contains("WD80") && !m.contains("WD100") && !m.contains("WD120") && !m.contains("WD140"))
            || ["WD20EZAZ", "WD40EZAZ", "WD60EZAZ"].contains(where: m.contains)
    }

    /// Our own reading of the numbers, stricter than the drive's pass/fail.
    var grade: (text: String, color: Color, why: String) {
        if smart.selfTest?.lastFailed == true || smart.selfTest?.log.first?.passed == false && smart.selfTest?.log.first?.result.hasPrefix("failed") == true {
            return ("FAILING", Palette.bad, "Its last self-test failed: \(smart.selfTest?.log.first?.result ?? smart.selfTest?.status ?? "")")
        }
        if smart.verdict == "failed" || !smart.issues.isEmpty { return ("FAILING", Palette.bad, smart.issues.first ?? "The drive reports failure") }
        if pending > 0 { return ("FAILING", Palette.bad, "\(pending) sectors waiting to be remapped: it is losing data now") }
        if realloc > 100 { return ("FAILING", Palette.bad, "\(realloc) sectors already remapped") }
        if realloc > 0 { return ("WATCH", Palette.warn, "\(realloc) sectors remapped. Usable, not for the only copy") }
        if uncorrectable > 0 { return ("WATCH", Palette.warn, "\(uncorrectable) read errors it could not correct, at some point in its life") }
        if crc > 0 { return ("OK", Palette.ok, "\(crc) cable/connector errors logged (lifetime count, not the drive itself)") }
        if smart.verdict == "unknown" { return ("OK?", Palette.gray, "No bad counters, but the drive gives no verdict of its own") }
        return ("GOOD", Palette.ok, "No bad counters")
    }
    var age: String { hours == 0 ? "?" : hours < 24 * 60 ? "\(hours) h" : String(format: "%.1f yr", Double(hours) / 8766) }
}

enum DriveLog {
    static let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DriveManager/drives.json")

    static func load() -> [String: DriveRecord] {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return (try? d.decode([String: DriveRecord].self, from: Data(contentsOf: url))) ?? [:]
    }
    static func save(_ log: [String: DriveRecord]) {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? e.encode(log).write(to: url, options: .atomic)
    }

    /// Folds the SMART readings of plugged-in docks into the log. Returns true when something changed.
    static func record(_ devices: [Device], name: (Device) -> String, into log: inout [String: DriveRecord]) -> Bool {
        var changed = false
        let now = Date()
        for d in devices where d.connected {
            for s in d.smart ?? [] {
                guard let id = s.driveId, !id.isEmpty else { continue }
                var r = log[id] ?? DriveRecord(id: id, model: s.model, firmware: s.firmware ?? "", capacity: s.capacity ?? 0, firstSeen: now, lastSeen: now, lastDock: name(d), smart: s)
                let fresh = log[id] == nil || r.smart.attrs != s.attrs || r.smart.verdict != s.verdict
                r.smart = s; r.model = s.model; r.firmware = s.firmware ?? r.firmware; r.capacity = s.capacity ?? r.capacity; r.lastDock = name(d)
                let snap = DriveSnapshot(at: now, hours: r.hours, realloc: r.realloc, pending: r.pending, uncorrectable: r.uncorrectable, crc: r.crc)
                if let last = r.history.last, last.realloc == snap.realloc, last.pending == snap.pending, last.uncorrectable == snap.uncorrectable, last.crc == snap.crc, snap.hours - last.hours < 24 {} else { r.history.append(snap) }
                if fresh || now.timeIntervalSince(r.lastSeen) > 3600 { r.lastSeen = now; changed = true }
                log[id] = r
            }
        }
        return changed
    }

    static func report(_ records: [DriveRecord]) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        var out = "# Drive log\n\nWritten \(f.string(from: Date())) by Drive Manager. \(records.count) drives.\n\n"
        out += "| Label | Model | Size | Firmware | Powered on | Grade | Remapped | Pending | Uncorrectable | Cable errors | Decision | Last seen |\n|---|---|---|---|---|---|---|---|---|---|---|---|\n"
        for r in records {
            out += "| \(r.label) | \(r.model)\(r.shingled ? " (SMR)" : "") | \(fmtBytes(r.capacity)) | \(r.firmware) | \(r.age) | \(r.grade.text) | \(r.realloc) | \(r.pending) | \(r.uncorrectable) | \(r.crc) | \(r.fate.rawValue) | \(f.string(from: r.lastSeen)) in \(r.lastDock) |\n"
        }
        for r in records {
            out += "\n## \(r.label.isEmpty ? r.model : r.label + ": " + r.model)\n\n- Drive id: \(r.id.prefix(16))\n- \(r.grade.text): \(r.grade.why)\n"
            if !r.notes.isEmpty { out += "- Notes: \(r.notes)\n" }
            for c in r.smart.issues + r.smart.concerns { out += "- \(c)\n" }
            if let t = r.smart.selfTest {
                out += "- Self-test: \(t.status)\(t.ataErrorCount.map { ", \($0) errors in the error log" } ?? "")\n"
                for e in t.log.prefix(6) { out += "  - \(e.type) at \(e.lifetimeHours) h: \(e.result)\(e.firstFailingLBA.map { " (LBA \($0))" } ?? "")\n" }
            }
            out += "\n| # | Attribute | Value | Worst | Threshold | Raw |\n|---|---|---|---|---|---|\n"
            for a in r.smart.attrs { out += "| \(a.id) | \(a.name) | \(a.value.map(String.init) ?? "") | \(a.worst.map(String.init) ?? "") | \(a.threshold.map(String.init) ?? "") | \(a.display) |\n" }
        }
        return out
    }
}

struct DriveLogView: View {
    @EnvironmentObject var store: Store
    @State private var picked: String?
    private var records: [DriveRecord] { store.allDriveLog.sorted { ($0.lastSeen, $0.model) > ($1.lastSeen, $1.model) } }
    private var present: Set<String> { Set(store.allDevices.filter(\.connected).flatMap { ($0.smart ?? []).compactMap(\.driveId) }) }

    var body: some View {
        let now = present
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Every bare drive that has been in a dock. Put a drive in, press Refresh all, and it is logged here for good.")
                    .font(.system(size: 12)).foregroundStyle(Palette.dim)
                Spacer()
                Button("Export report…") { export() }.disabled(records.isEmpty)
            }.padding(12)
            if records.isEmpty {
                Text("No drives logged yet. SMART is read through the USBSmart app, for SATA drives in USB docks.").foregroundStyle(Palette.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(records, selection: $picked) { r in
                        HStack(spacing: 10) {
                            GenericIconView(icon: r.isSpinning ? .hdd : .sataSSD).frame(width: 30, height: 30).background(Color.white, in: RoundedRectangle(cornerRadius: 5))
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(r.label.isEmpty ? r.model : r.label).font(.system(size: 13, weight: .bold, design: .monospaced)).lineLimit(1)
                                    MakerBadge(model: r.model)
                                    if now.contains(r.id) { Badge(bucket: Bucket(order: 0, label: "IN DOCK", color: Palette.blue)) }
                                    if r.shingled { Badge(bucket: Bucket(order: 0, label: "SMR", color: Palette.purple)) }
                                }
                                Text("\(r.label.isEmpty ? "" : r.model + " · ")\(fmtBytes(r.capacity)) · fw \(r.firmware) · on \(r.age) · \(r.fate.rawValue)")
                                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.dim).lineLimit(1)
                            }
                            Spacer()
                            Badge(bucket: Bucket(order: 0, label: r.grade.text, color: r.grade.color))
                        }.padding(.vertical, 3).tag(r.id)
                    }.frame(minWidth: 420)
                    if let r = records.first(where: { $0.id == picked }) ?? records.first { DriveSheet(record: r, inDock: now.contains(r.id)).frame(minWidth: 380) }
                }
            }
        }
    }

    private func export() {
        let p = NSSavePanel(); p.nameFieldStringValue = "Drive log.md"
        if p.runModal() == .OK, let u = p.url { try? DriveLog.report(records).write(to: u, atomically: true, encoding: .utf8) }
    }
}

private struct DriveSheet: View {
    @EnvironmentObject var store: Store
    var record: DriveRecord
    var inDock: Bool
    @State private var confirmForget = false
    @State private var pendingTest: String?
    var body: some View {
        let g = record.grade
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) { Text(record.model).font(.system(size: 18, weight: .heavy, design: .monospaced)); MakerBadge(model: record.model, height: 18) }
                Text("\(fmtBytes(record.capacity)) · firmware \(record.firmware) · powered on \(record.age)\(record.temp > 0 && inDock ? " · \(record.temp)°C" : "")")
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.dim)
                Text(inDock ? "In \(record.lastDock) now" : "Last seen \(record.lastSeen.formatted(date: .abbreviated, time: .shortened)) in \(record.lastDock)")
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(inDock ? Palette.blue : Palette.dim)
                HStack(alignment: .top) { Badge(bucket: Bucket(order: 0, label: g.text, color: g.color)); Text(g.why).font(.system(size: 12)) }
                if record.shingled { Text("Shingled (SMR) drive: fine as a cold archive copy, slow and risky in a NAS or RAID.").font(.system(size: 12)).foregroundStyle(Palette.purple) }
                ForEach(record.smart.issues + record.smart.concerns, id: \.self) { Text("• " + $0).font(.system(size: 12)).foregroundStyle(Palette.warn) }
                selfTestSection
                TextField("Sticker label (what you wrote on the drive)", text: Binding(get: { record.label }, set: { v in store.setDrive(record.id) { $0.label = v } })).textFieldStyle(.roundedBorder)
                Picker("Decision", selection: Binding(get: { record.fate }, set: { v in store.setDrive(record.id) { $0.fate = v } })) { ForEach(Fate.allCases) { Text($0.rawValue).tag($0) } }
                TextField("Notes: where it came from, what was on it", text: Binding(get: { record.notes }, set: { v in store.setDrive(record.id) { $0.notes = v } }), axis: .vertical).textFieldStyle(.roundedBorder)
                if record.history.count > 1 {
                    Text("HISTORY").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(Palette.dim)
                    ForEach(record.history.suffix(8), id: \.self) { h in
                        Text("\(h.at.formatted(date: .numeric, time: .omitted))  remapped \(h.realloc)  pending \(h.pending)  uncorrectable \(h.uncorrectable)  cable \(h.crc)").font(.system(size: 11, design: .monospaced))
                    }
                }
                Text("SMART ATTRIBUTES").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(Palette.dim)
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                    GridRow { Text("#"); Text("Attribute"); Text("Val"); Text("Worst"); Text("Thr"); Text("Raw") }.foregroundStyle(Palette.dim)
                    ForEach(record.smart.attrs) { a in
                        let low = (a.threshold ?? 0) > 0 && (a.value ?? 255) <= (a.threshold ?? 0)
                        GridRow {
                            Text("\(a.id)"); Text(a.name); Text(a.value.map(String.init) ?? ""); Text(a.worst.map(String.init) ?? ""); Text(a.threshold.map(String.init) ?? ""); Text(a.display)
                        }.foregroundStyle(low ? Palette.bad : .primary)
                    }
                }.font(.system(size: 11, design: .monospaced))
                Button("Remove from log", role: .destructive) { confirmForget = true }
                    .confirmationDialog("Remove \(record.model) from the log?", isPresented: $confirmForget) {
                        Button("Remove", role: .destructive) { store.forgetDrive(record.id) }
                    } message: { Text("Deletes this drive's log entry, label and notes. The drive itself is not touched.") }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }.background(Palette.panel)
        .confirmationDialog("Run a \(pendingTest ?? "") self-test on \(record.model)?", isPresented: Binding(get: { pendingTest != nil }, set: { if !$0 { pendingTest = nil } })) {
            Button(pendingTest == "abort" ? "Stop the test" : "Start \(pendingTest ?? "") test") { if let k = pendingTest { store.selfTest(drive: record.id, kind: k) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Runs: \(Smart.command) \(store.bsd(ofDrive: record.id) ?? "disk?") --selftest \(pendingTest ?? "")\n\nThe drive tests itself in the background and writes no data. "
                 + (pendingTest == "long" ? "A long test reads every sector\(record.smart.selfTest?.longMinutes.map { ", about \($0 / 60) h \($0 % 60) min" } ?? "") and is hard on a failing drive: copy off anything you need first. " : "")
                 + "Unplugging or sleeping the dock stops it.")
        }
    }

    @ViewBuilder private var selfTestSection: some View {
        let t = record.smart.selfTest
        Text("SELF-TEST").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(Palette.dim)
        if let t {
            Text(t.running ? "Running, \(t.percentRemaining ?? 0)% left" : "Last: \(t.status)").font(.system(size: 12, design: .monospaced))
                .foregroundStyle(t.running ? Palette.blue : t.lastFailed ? Palette.bad : .primary)
            if let n = t.ataErrorCount, n > 0 { Text("\(n) errors in the drive's error log").font(.system(size: 12)).foregroundStyle(Palette.warn) }
            ForEach(Array(t.log.prefix(6).enumerated()), id: \.offset) { _, e in
                Text("\(e.type) at \(e.lifetimeHours) h: \(e.result)\(e.firstFailingLBA.map { " (LBA \($0))" } ?? "")")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(e.passed ? Palette.dim : Palette.bad)
            }
        } else {
            Text("No self-test data. This needs USBSmart 0.5.0 or later.").font(.system(size: 12)).foregroundStyle(Palette.dim)
        }
        if inDock {
            HStack {
                if let b = store.busy[record.id] { ProgressView().controlSize(.small); Text(b).font(.system(size: 12)) }
                else if t?.running == true { Button("Stop test") { pendingTest = "abort" } }
                else {
                    Button("Short test\(t?.shortMinutes.map { " (\($0) min)" } ?? "")") { pendingTest = "short" }
                    Button("Long test\(t?.longMinutes.map { " (\($0 / 60) h \($0 % 60) m)" } ?? "")") { pendingTest = "long" }
                }
            }
        }
    }
}
