import Foundation
import CryptoKit

struct CopyOptions {
    var verify = true              // re-read every copied file from the destination and compare checksums
    var skipIdentical = true       // same size and modified time: leave it
    var overwriteChanged = false   // off: a file that exists and differs is reported, not replaced
    var workers = 4
}

struct CopyIssue: Identifiable {
    let id = UUID()
    var path: String
    var message: String
    var warning: Bool
}

struct CopyStats {
    var phase = "Scanning"
    var totalFiles = 0, doneFiles = 0, skipped = 0, cloned = 0
    var totalBytes: Int64 = 0, doneBytes: Int64 = 0
    var current = ""
    var issues: [CopyIssue] = []
    var finished = false
    var errors: Int { issues.filter { !$0.warning }.count }
}

/// Copies folders the way RapidCopy does: cache-bypassing reads, a separate writer, checksum while
/// reading, then a read-back verify. Sources are only ever opened read-only. Nothing is deleted;
/// existing files are replaced only when `overwriteChanged` is on, and then by an atomic rename.
final class CopyRun: @unchecked Sendable {
    let sources: [URL]
    let dest: URL
    let options: CopyOptions
    let logURL: URL

    private let lock = NSLock()
    private var stats = CopyStats()
    private var cancelled = false
    private var log: FileHandle?

    private struct Item { var src: String; var dst: String; var size: Int64; var kind: Kind }
    private enum Kind { case file, dir, link }

    private static let skipNames: Set<String> = [".DS_Store", ".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems", ".DocumentRevisions-V100"]
    private static let chunk = 8 << 20

    init(sources: [URL], dest: URL, options: CopyOptions) {
        self.sources = sources; self.dest = dest; self.options = options
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DriveManager/logs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmmss"
        logURL = dir.appendingPathComponent("copy-\(f.string(from: Date())).log")
    }

    func snapshot() -> CopyStats { lock.lock(); defer { lock.unlock() }; return stats }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    private func update(_ f: (inout CopyStats) -> Void) { lock.lock(); f(&stats); lock.unlock() }

    private func write(_ line: String) {
        lock.lock(); log?.write((line + "\n").data(using: .utf8)!); lock.unlock()
    }
    private func issue(_ path: String, _ message: String, warning: Bool = false) {
        update { $0.issues.append(CopyIssue(path: path, message: message, warning: warning)) }
        write("\(warning ? "WARN" : "ERROR")\t\(path)\t\(message)")
    }
    private static func err() -> String { String(cString: strerror(errno)) }

    /// The true path, with every symlink resolved (URL's own resolver rewrites /private paths).
    static func real(_ u: URL) -> URL {
        guard let p = realpath(u.path, nil) else { return u.standardizedFileURL }
        defer { free(p) }
        return URL(fileURLWithPath: String(cString: p))
    }

    /// Returns a reason the copy must not start, or nil.
    static func validate(sources: [URL], dest: URL) -> String? {
        var isDir: ObjCBool = false
        let d = real(dest).path
        guard FileManager.default.fileExists(atPath: d, isDirectory: &isDir), isDir.boolValue else { return "The destination is not a folder." }
        guard access(d, W_OK) == 0 else { return "The destination can't be written to." }
        if sources.isEmpty { return "Pick something to copy." }
        for s in sources {
            let sp = real(s).path
            guard FileManager.default.fileExists(atPath: sp) else { return "Missing: \(sp)" }
            let target = (d as NSString).appendingPathComponent(s.lastPathComponent)
            if target == sp { return "\(s.lastPathComponent) is already in that folder." }
            if (target + "/").hasPrefix(sp + "/") { return "The destination is inside \(s.lastPathComponent)." }
        }
        return nil
    }

    func run() {
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        log = try? FileHandle(forWritingTo: logURL)
        write("COPY\t\(sources.map(\.path).joined(separator: ", "))\t->\t\(dest.path)\tverify=\(options.verify) skipIdentical=\(options.skipIdentical) overwriteChanged=\(options.overwriteChanged)")
        defer {
            let s = snapshot()
            write("END\t\(s.phase)\tfiles=\(s.doneFiles)/\(s.totalFiles) skipped=\(s.skipped) cloned=\(s.cloned) bytes=\(s.doneBytes) errors=\(s.errors)")
            try? log?.close()
        }
        if let why = Self.validate(sources: sources, dest: dest) {
            issue(dest.path, why); update { $0.phase = "Refused"; $0.finished = true }; return
        }

        // 1. Scan
        var items: [Item] = []
        for s in sources { scan(Self.real(s), into: &items) }
        let total = items.reduce(Int64(0)) { $0 + ($1.kind == .file ? $1.size : 0) }
        update { $0.totalFiles = items.filter { $0.kind != .dir }.count; $0.totalBytes = total }
        var probe = stat()
        let need = items.reduce(Int64(0)) { $0 + ($1.kind == .file && lstat($1.dst, &probe) != 0 ? $1.size : 0) }
        if let free = try? dest.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity, Int64(free) < need, !sameVolume(items.first?.src, dest.path) {
            issue(dest.path, "Not enough room: needs \(fmtBytes(need)), \(fmtBytes(Int64(free))) free.")
            update { $0.phase = "Refused"; $0.finished = true }; return
        }

        // 2. Folders first, parents before children
        update { $0.phase = "Copying" }
        for i in items where i.kind == .dir {
            do { try FileManager.default.createDirectory(atPath: i.dst, withIntermediateDirectories: true) } catch { issue(i.dst, "Can't create folder: \(error.localizedDescription)") }
        }

        // 3. Files, several at a time
        let files = items.filter { $0.kind != .dir }
        var next = 0
        let pick = NSLock()
        let group = DispatchGroup()
        for _ in 0..<max(1, options.workers) {
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                while !self.isCancelled {
                    pick.lock(); let idx = next; next += 1; pick.unlock()
                    guard idx < files.count else { break }
                    let it = files[idx]
                    self.update { $0.current = it.src }
                    if it.kind == .link { self.copyLink(it) } else { self.copyFile(it) }
                    self.update { $0.doneFiles += 1 }
                }
            }
        }
        group.wait()

        // 4. Folder dates and attributes, deepest first
        if !isCancelled {
            for i in items.reversed() where i.kind == .dir {
                _ = copyfile(i.src, i.dst, nil, copyfile_flags_t(COPYFILE_STAT | COPYFILE_XATTR))
            }
        }
        let s = snapshot()
        let wasCancelled = isCancelled
        update { $0.phase = wasCancelled ? "Cancelled" : s.errors > 0 ? "Finished with \(s.errors) error\(s.errors == 1 ? "" : "s")" : "Done"; $0.finished = true; $0.current = "" }
    }

    private func sameVolume(_ a: String?, _ b: String) -> Bool {
        guard let a else { return false }
        var sa = stat(), sb = stat()
        return stat(a, &sa) == 0 && stat(b, &sb) == 0 && sa.st_dev == sb.st_dev
    }

    private func scan(_ src: URL, into items: inout [Item]) {
        let root = Self.real(dest).appendingPathComponent(src.lastPathComponent).path
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        func item(_ u: URL, _ dst: String) -> Item? {
            guard let v = try? u.resourceValues(forKeys: Set(keys)) else { issue(u.path, "Can't read"); return nil }
            if v.isSymbolicLink == true { return Item(src: u.path, dst: dst, size: 0, kind: .link) }
            if v.isDirectory == true { return Item(src: u.path, dst: dst, size: 0, kind: .dir) }
            if v.isRegularFile == true { return Item(src: u.path, dst: dst, size: Int64(v.fileSize ?? 0), kind: .file) }
            issue(u.path, "Skipped: not a regular file", warning: true); return nil
        }
        guard let top = item(src, root) else { return }
        items.append(top)
        guard top.kind == .dir else { return }
        var fs = statfs(); _ = statfs(src.path, &fs)
        let fsType = withUnsafePointer(to: &fs.f_fstypename) { $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) } }
        let dropAppleDouble = fsType == "exfat" || fsType == "msdos"
        guard let e = FileManager.default.enumerator(at: src, includingPropertiesForKeys: keys, options: [.producesRelativePathURLs], errorHandler: { url, error in
            self.issue(url.path, "Can't read: \(error.localizedDescription)"); return true
        }) else { return }
        for case let u as URL in e {
            if isCancelled { return }
            let name = u.lastPathComponent
            if Self.skipNames.contains(name) || name.hasSuffix(".dmpart") || (dropAppleDouble && name.hasPrefix("._")) {
                if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { e.skipDescendants() }
                continue
            }
            if let it = item(u, (root as NSString).appendingPathComponent(u.relativePath)) {
                items.append(it)
                if items.count % 500 == 0 { update { $0.totalFiles = items.count; $0.current = u.path } }
            }
        }
    }

    private func copyLink(_ it: Item) {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = readlink(it.src, &buf, buf.count - 1)
        guard n >= 0 else { issue(it.src, "Can't read link: \(Self.err())"); return }
        var st = stat()
        if lstat(it.dst, &st) == 0 { update { $0.skipped += 1 }; return }
        if symlink(String(cString: buf), it.dst) != 0 { issue(it.dst, "Can't create link: \(Self.err())") }
    }

    private func copyFile(_ it: Item) {
        var sst = stat()
        guard lstat(it.src, &sst) == 0 else { issue(it.src, "Can't read: \(Self.err())"); return }
        var dstat = stat()
        if lstat(it.dst, &dstat) == 0 {
            let same = (dstat.st_mode & S_IFMT) == S_IFREG && dstat.st_size == sst.st_size && abs(dstat.st_mtimespec.tv_sec - sst.st_mtimespec.tv_sec) <= 2
            if same && options.skipIdentical { update { $0.skipped += 1; $0.doneBytes += it.size }; return }
            if !options.overwriteChanged {
                issue(it.dst, same ? "Already there; left alone" : "Exists and differs from the source; left alone", warning: true)
                update { $0.skipped += 1; $0.doneBytes += it.size }; return
            }
        }
        let dir = (it.dst as NSString).deletingLastPathComponent
        let tmp = (dir as NSString).appendingPathComponent("." + (it.dst as NSString).lastPathComponent + ".dmpart")
        unlink(tmp)

        // Same APFS volume: an instant copy-on-write clone, exact by construction.
        var dirStat = stat()
        if stat(dir, &dirStat) == 0, dirStat.st_dev == sst.st_dev, clonefile(it.src, tmp, 0) == 0 {
            if rename(tmp, it.dst) == 0 { update { $0.cloned += 1; $0.doneBytes += it.size } } else { issue(it.dst, "Can't put clone in place: \(Self.err())"); unlink(tmp) }
            return
        }

        let sfd = open(it.src, O_RDONLY)
        guard sfd >= 0 else { issue(it.src, "Can't open: \(Self.err())"); update { $0.doneBytes += it.size }; return }
        defer { close(sfd) }
        let dfd = open(tmp, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard dfd >= 0 else { issue(it.dst, "Can't create: \(Self.err())"); update { $0.doneBytes += it.size }; return }
        let big = it.size >= 4 << 20
        if big {
            _ = fcntl(sfd, F_NOCACHE, 1); _ = fcntl(sfd, F_RDAHEAD, 1); _ = fcntl(dfd, F_NOCACHE, 1)
            var store = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE, fst_offset: 0, fst_length: off_t(it.size), fst_bytesalloc: 0)
            _ = fcntl(dfd, F_PREALLOCATE, &store)
        }

        // Reader on this thread, writer on its own queue, at most 4 buffers in flight.
        var hasher = SHA256()
        let pool = DispatchSemaphore(value: 4)
        let writer = DispatchQueue(label: "copy.writer")
        var writeErr: Int32 = 0
        var readErr: Int32 = 0
        var copied: Int64 = 0
        while true {
            if isCancelled { readErr = ECANCELED; break }
            pool.wait()
            var raw: UnsafeMutableRawPointer?
            guard posix_memalign(&raw, 16384, Self.chunk) == 0, let buf = raw else { pool.signal(); readErr = ENOMEM; break }
            let n = read(sfd, buf, Self.chunk)
            if n <= 0 { if n < 0 { readErr = errno }; free(buf); pool.signal(); break }
            if options.verify { hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buf, count: n)) }
            copied += Int64(n)
            writer.async {
                if writeErr == 0 {
                    var off = 0
                    while off < n {
                        let w = Darwin.write(dfd, buf + off, n - off)
                        if w <= 0 { writeErr = errno; break }
                        off += w
                    }
                }
                free(buf); pool.signal()
                self.update { $0.doneBytes += Int64(n) }
            }
        }
        writer.sync {}
        func fail(_ where_: String, _ msg: String) {
            close(dfd); unlink(tmp); issue(where_, msg)
            update { $0.doneBytes += it.size - copied }
        }
        if readErr == ECANCELED { close(dfd); unlink(tmp); return }
        if readErr != 0 { fail(it.src, "Read failed: \(String(cString: strerror(readErr)))"); return }
        if writeErr != 0 { fail(it.dst, "Write failed: \(String(cString: strerror(writeErr)))"); return }
        if copied != it.size, copied != Int64(sst.st_size) { issue(it.src, "Size changed while copying", warning: true) }

        // Dates, permissions, flags, extended attributes and ACLs.
        if fcopyfile(sfd, dfd, nil, copyfile_flags_t(COPYFILE_STAT | COPYFILE_XATTR | COPYFILE_ACL)) != 0,
           fcopyfile(sfd, dfd, nil, copyfile_flags_t(COPYFILE_STAT | COPYFILE_XATTR)) != 0,
           fcopyfile(sfd, dfd, nil, copyfile_flags_t(COPYFILE_STAT)) != 0 {
            issue(it.dst, "Copied, but dates and attributes could not be set", warning: true)
        }
        if options.verify { _ = fsync(dfd) }
        close(dfd)

        if options.verify {
            let want = hasher.finalize()
            let vfd = open(tmp, O_RDONLY)
            guard vfd >= 0 else { unlink(tmp); issue(it.dst, "Can't re-open to verify: \(Self.err())"); return }
            _ = fcntl(vfd, F_NOCACHE, 1)
            var h = SHA256()
            var raw: UnsafeMutableRawPointer?
            _ = posix_memalign(&raw, 16384, Self.chunk)
            var bad = false
            while let buf = raw {
                let n = read(vfd, buf, Self.chunk)
                if n < 0 { bad = true }
                if n <= 0 { break }
                h.update(bufferPointer: UnsafeRawBufferPointer(start: buf, count: n))
            }
            free(raw); close(vfd)
            if bad || h.finalize() != want {
                unlink(tmp); issue(it.dst, "VERIFY FAILED: the copy read back differently. Removed the bad copy."); return
            }
        }
        if rename(tmp, it.dst) != 0 { issue(it.dst, "Can't put file in place: \(Self.err())"); unlink(tmp) }
    }
}
