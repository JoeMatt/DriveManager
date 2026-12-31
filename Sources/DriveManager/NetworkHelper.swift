import Foundation
import Security

// The root helper that carries out network changes, and the app's side of talking to it.
//
// The rule it keeps: a change is only ever applied together with the way back. The way back is
// written to disk first, then the change runs, then a countdown starts inside the helper. If
// nobody says "keep" before it ends, the helper puts the old settings back, whether or not the
// app, the connection or the Mac itself survived the change.

/// A change that has been applied and is waiting to be kept or undone.
struct NetPending: Codable, Equatable {
    var id: String
    var changes: [NetChange]
    /// The changes that put things back, in the order to run them.
    var inverses: [NetChange]
    var appliedAt: Date
    var deadline: Date
    var remote = false
    /// The paired Mac that asked, when one did.
    var from: String? = nil
    /// How often putting things back has failed so far.
    var failedReverts = 0

    var title: String { changes.map(\.title).joined(separator: "; ") }
}

struct NetHelperConfig: Codable, Equatable {
    /// The user the helper answers to.
    var owner: uid_t = 0
    /// Whether paired Macs may ask for changes. Off until switched on at this Mac.
    var remoteAllowed = false
}

struct NetChangeStatus: Codable, Equatable {
    var version = NetHelper.version
    var pending: NetPending? = nil
    /// Seconds until the pending change is undone.
    var remaining = 0
    /// The last change that was kept, which can still be undone by hand.
    var last: NetPending? = nil
    var remoteAllowed = false
    var dryRun = false
}

/// Applies, keeps and undoes changes. It is not thread safe: the helper calls it on one queue.
final class NetChangeEngine {
    let backend: NetSettingsBackend
    let directory: URL
    var now: () -> Date
    private(set) var pending: NetPending?
    private(set) var last: NetPending?
    private var nextRetry = Date.distantPast

    /// Putting things back is retried every 5 seconds, this many times, before giving up.
    static let retries = 120

    init(backend: NetSettingsBackend, directory: URL, now: @escaping () -> Date = Date.init) {
        self.backend = backend
        self.directory = directory
        self.now = now
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        pending = load("pending.json")
        last = load("last.json")
    }

    private func load(_ name: String) -> NetPending? {
        (try? Data(contentsOf: directory.appendingPathComponent(name))).flatMap { try? JSONDecoder().decode(NetPending.self, from: $0) }
    }

    /// Writes or removes a state file. False when it could not be written.
    @discardableResult
    private func save(_ value: NetPending?, _ name: String) -> Bool {
        let url = directory.appendingPathComponent(name)
        guard let value else { try? FileManager.default.removeItem(at: url); return true }
        guard let data = try? JSONEncoder().encode(value) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    func log(_ line: String) {
        let text = ISO8601DateFormatter().string(from: now()) + " " + line + "\n"
        let url = directory.appendingPathComponent("changes.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(text.utf8))
        } else {
            try? Data(text.utf8).write(to: url)
        }
    }

    var remaining: Int { pending.map { max(0, Int($0.deadline.timeIntervalSince(now()).rounded(.up))) } ?? 0 }

    /// Checks a list of changes against the settings as they are, one after the other.
    static func check(_ changes: [NetChange], current: NetSettings, context: NetChangeContext) -> (problems: [String], inverses: [NetChange]) {
        guard !changes.isEmpty else { return (["There is nothing to change."], []) }
        guard changes.count <= 12 else { return (["At most 12 changes at once."], []) }
        var settings = current
        var problems: [String] = []
        var inverses: [NetChange] = []
        for change in changes {
            problems += NetChangePlan.problems(change, current: settings, context: context)
            if let inverse = NetChangePlan.inverse(of: change, in: settings) { inverses.insert(inverse, at: 0) }
            settings = settings.applying(change)
        }
        return (problems, problems.isEmpty ? inverses : [])
    }

    private func run(_ changes: [NetChange]) -> [String] {
        var errors: [String] = []
        for change in changes {
            for command in NetChangePlan.commands(for: change) {
                if let error = backend.run(command, for: change) { errors.append(error) }
            }
        }
        return errors
    }

    func apply(_ changes: [NetChange], context: NetChangeContext, seconds: Int, from: String? = nil) -> (pending: NetPending?, problems: [String]) {
        if pending != nil { return (nil, ["Another change is still waiting to be kept or undone."]) }
        let checked = Self.check(changes, current: backend.read(), context: context)
        guard checked.problems.isEmpty else { return (nil, checked.problems) }
        let start = now()
        let new = NetPending(id: UUID().uuidString, changes: changes, inverses: checked.inverses, appliedAt: start,
                             deadline: start.addingTimeInterval(Double(seconds)), remote: context.remote, from: context.remote ? from : nil)
        // The way back goes to disk before anything changes, so a crash half way is still undone.
        guard save(new, "pending.json") else { return (nil, ["The helper could not save the way back, so nothing was changed."]) }
        pending = new
        for (index, change) in changes.enumerated() {
            for command in NetChangePlan.commands(for: change) {
                guard let error = backend.run(command, for: change) else { continue }
                // Undo what was done so far, this change included.
                let undo = Array(new.inverses.suffix(index + 1))
                let undoErrors = run(undo)
                log("FAILED \(new.title): \(error)" + (undoErrors.isEmpty ? ", old settings put back" : ", and putting back failed: \(undoErrors.joined(separator: "; "))"))
                if undoErrors.isEmpty {
                    pending = nil
                    save(nil, "pending.json")
                    return (nil, [error, "The old settings were put back."])
                }
                // Keep it pending with the countdown over, so putting back is retried.
                pending?.deadline = start
                pending?.failedReverts = 1
                save(pending, "pending.json")
                return (nil, [error, "Putting the old settings back also failed and is being retried: " + undoErrors.joined(separator: "; ")])
            }
        }
        log("APPLIED \(new.title)\(context.remote ? " (asked by the paired Mac \(from ?? "?"))" : ""), undone in \(seconds) s unless kept")
        return (new, [])
    }

    func confirm(_ id: String) -> Bool {
        guard let p = pending, p.id == id, p.failedReverts == 0, now() < p.deadline else { return false }
        last = p
        save(p, "last.json")
        pending = nil
        save(nil, "pending.json")
        log("KEPT \(p.title)")
        return true
    }

    /// Puts the old settings back now. False when a command failed; it stays pending then.
    @discardableResult
    func revert(reason: String) -> Bool {
        guard var p = pending else { return false }
        let errors = run(p.inverses)
        if errors.isEmpty {
            pending = nil
            save(nil, "pending.json")
            log("UNDONE \(p.title): \(reason)")
            return true
        }
        p.failedReverts += 1
        p.deadline = min(p.deadline, now())
        log("UNDO FAILED \(p.title) (try \(p.failedReverts)): \(errors.joined(separator: "; "))")
        if p.failedReverts >= Self.retries {
            // Stop blocking new changes. It stays available as the last change, to undo by hand.
            log("GAVE UP putting back \(p.title)")
            last = p
            save(p, "last.json")
            pending = nil
            save(nil, "pending.json")
        } else {
            pending = p
            save(p, "pending.json")
        }
        return false
    }

    /// Undoes the last change that was kept. It is a change like any other, with its own countdown.
    func undoLast(context: NetChangeContext, seconds: Int) -> (pending: NetPending?, problems: [String]) {
        guard let l = last else { return (nil, ["There is no kept change to undo."]) }
        return apply(l.inverses, context: context, seconds: seconds)
    }

    /// Called every second: undoes a change whose countdown ran out.
    func expire() {
        guard let p = pending, now() >= p.deadline, now() >= nextRetry else { return }
        if !revert(reason: p.failedReverts == 0 ? "nobody kept it in time" : "retry") { nextRetry = now().addingTimeInterval(5) }
    }
}

// MARK: The conversation between app and helper

struct NetHelperRequest: Codable {
    /// status, apply, confirm, revert, undo or allowRemote.
    var op: String
    var changes: [NetChange]? = nil
    var context: NetChangeContext? = nil
    var id: String? = nil
    var seconds: Int? = nil
    var allow: Bool? = nil
    /// The paired Mac that asked, for the log.
    var from: String? = nil
    /// Proof that an administrator agreed, from macOS (an authorization in external form).
    var auth: Data? = nil
}

struct NetHelperReply: Codable {
    var ok: Bool
    var problems: [String] = []
    var status = NetChangeStatus()
}

/// The helper's decisions, apart from sockets and launchd, so they can be tested.
final class NetHelperCore {
    let engine: NetChangeEngine
    let dryRun: Bool
    var config: NetHelperConfig
    let configURL: URL
    /// Checks the proof of an administrator's agreement.
    var authorize: (Data?) -> Bool

    init(engine: NetChangeEngine, dryRun: Bool, authorize: @escaping (Data?) -> Bool) {
        self.engine = engine
        self.dryRun = dryRun
        self.authorize = authorize
        configURL = engine.directory.appendingPathComponent("config.json")
        config = (try? Data(contentsOf: configURL)).flatMap { try? JSONDecoder().decode(NetHelperConfig.self, from: $0) } ?? NetHelperConfig()
    }

    var status: NetChangeStatus {
        NetChangeStatus(pending: engine.pending, remaining: engine.remaining, last: engine.last, remoteAllowed: config.remoteAllowed, dryRun: dryRun)
    }

    /// The countdown: 60 seconds unless asked otherwise, never under 30 or over 300 on a real Mac.
    func seconds(_ asked: Int?) -> Int { dryRun ? max(1, asked ?? 60) : min(300, max(30, asked ?? 60)) }

    /// Root, and the user the helper was installed for. Nobody else gets an answer.
    func answers(_ peer: uid_t) -> Bool { dryRun || peer == 0 || peer == config.owner }

    func handle(_ request: NetHelperRequest, peer: uid_t) -> NetHelperReply {
        func reply(_ problems: [String] = []) -> NetHelperReply { NetHelperReply(ok: problems.isEmpty, problems: problems, status: status) }
        guard answers(peer) else { return reply(["This helper answers only to the user who installed it."]) }
        let trusted = dryRun || peer == 0
        switch request.op {
        case "status":
            return reply()
        case "apply", "undo":
            let context = request.context ?? NetChangeContext()
            if context.remote {
                guard config.remoteAllowed else { return reply(["Changes from paired Macs are switched off on this Mac."]) }
            } else {
                guard trusted || authorize(request.auth) else { return reply(["An administrator did not approve the change."]) }
            }
            let result = request.op == "undo"
                ? engine.undoLast(context: context, seconds: seconds(request.seconds))
                : engine.apply(request.changes ?? [], context: context, seconds: seconds(request.seconds), from: request.from.map { String($0.prefix(64)) })
            return reply(result.problems)
        case "confirm":
            return reply(engine.confirm(request.id ?? "") ? [] : ["There is no change with that number waiting to be kept. It may already have been undone."])
        case "revert":
            guard engine.pending != nil else { return reply(["No change is waiting."]) }
            return reply(engine.revert(reason: "asked") ? [] : ["Putting the old settings back failed. The helper keeps trying."])
        case "allowRemote":
            guard trusted || authorize(request.auth) else { return reply(["An administrator did not approve the change."]) }
            config.remoteAllowed = request.allow ?? false
            guard let data = try? JSONEncoder().encode(config), (try? data.write(to: configURL, options: .atomic)) != nil else {
                return reply(["The helper could not save the setting."])
            }
            engine.log("PAIRED MACS \(config.remoteAllowed ? "may" : "may not") ask for changes")
            return reply()
        default:
            return reply(["This helper does not know \"\(request.op)\". Run the setup again to update it."])
        }
    }
}

/// A Unix socket, with just what the helper and the app need.
enum NetHelperSocket {
    private static func address(_ path: String) -> sockaddr_un? {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: a.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes) }
        return a
    }

    private static func open(_ path: String, _ body: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32? {
        guard var a = address(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard result == 0 else { close(fd); return nil }
        return fd
    }

    static func listen(_ path: String) -> Int32? {
        unlink(path)
        guard let fd = open(path, { bind($0, $1, $2) }) else { return nil }
        // Anyone may connect; the helper then checks who it is.
        chmod(path, 0o666)
        guard Darwin.listen(fd, 8) == 0 else { close(fd); return nil }
        return fd
    }

    static func connect(_ path: String) -> Int32? { open(path) { Darwin.connect($0, $1, $2) } }

    static func timeout(_ fd: Int32, seconds: Int) {
        var t = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
    }

    static func peer(_ fd: Int32) -> uid_t? {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
    }

    /// One line, without its line break. Nil when the other side sent too much or nothing.
    static func readLine(_ fd: Int32, limit: Int = 512 * 1024) -> Data? {
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while out.count <= limit {
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            if let end = buffer[..<n].firstIndex(of: 10) { out.append(contentsOf: buffer[..<end]); return out }
            out.append(contentsOf: buffer[..<n])
        }
        return out.isEmpty || out.count > limit ? nil : out
    }

    static func writeLine(_ fd: Int32, _ data: Data) {
        var bytes = [UInt8](data) + [10]
        var sent = 0
        while sent < bytes.count {
            let n = bytes[sent...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n <= 0 { return }
            sent += n
        }
        bytes.removeAll()
    }
}

/// The app's and the command line's way to the helper. Each call blocks, so call it off the main thread.
struct NetHelperClient {
    var socket = NetHelper.socket

    func send(_ request: NetHelperRequest) -> NetHelperReply? {
        guard let fd = NetHelperSocket.connect(socket) else { return nil }
        defer { close(fd) }
        NetHelperSocket.timeout(fd, seconds: 90)
        guard let data = try? JSONEncoder().encode(request) else { return nil }
        NetHelperSocket.writeLine(fd, data)
        return NetHelperSocket.readLine(fd).flatMap { try? JSONDecoder().decode(NetHelperReply.self, from: $0) }
    }

    var status: NetChangeStatus? { send(NetHelperRequest(op: "status"))?.status }
}

// MARK: An administrator's agreement

/// macOS's own way to prove that an administrator agreed: the app asks (Touch ID or password),
/// macOS hands back a token, and the helper asks macOS whether the token is good.
enum NetAuthorization {
    static let right = "com.joemattiello.drivemanager.network.change"

    private static func withRights<T>(_ body: (UnsafePointer<AuthorizationRights>) -> T) -> T {
        right.withCString { name in
            var item = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &item) { pointer in
                var rights = AuthorizationRights(count: 1, items: pointer)
                return body(&rights)
            }
        }
    }

    /// Holds the agreement for as long as the request to the helper takes.
    final class Token {
        let form: Data
        private let reference: AuthorizationRef
        init(form: Data, reference: AuthorizationRef) { self.form = form; self.reference = reference }
        deinit { AuthorizationFree(reference, [.destroyRights]) }
    }

    /// Asks the person at this Mac. Nil when they decline or are not an administrator.
    static func ask() -> Token? {
        var reference: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &reference) == errAuthorizationSuccess, let reference else { return nil }
        let status = withRights { AuthorizationCopyRights(reference, $0, nil, [.interactionAllowed, .extendRights, .preAuthorize], nil) }
        var external = AuthorizationExternalForm()
        guard status == errAuthorizationSuccess, AuthorizationMakeExternalForm(reference, &external) == errAuthorizationSuccess else {
            AuthorizationFree(reference, [.destroyRights])
            return nil
        }
        let form = withUnsafeBytes(of: &external) { Data($0) }
        return Token(form: form, reference: reference)
    }

    /// The helper's check. It never shows a window: the token is good or it is not.
    static func verify(_ form: Data?) -> Bool {
        guard let form, form.count == MemoryLayout<AuthorizationExternalForm>.size else { return false }
        var external = AuthorizationExternalForm()
        withUnsafeMutableBytes(of: &external) { $0.copyBytes(from: form) }
        var reference: AuthorizationRef?
        guard AuthorizationCreateFromExternalForm(&external, &reference) == errAuthorizationSuccess, let reference else { return false }
        defer { AuthorizationFree(reference, []) }
        return withRights { AuthorizationCopyRights(reference, $0, nil, [.extendRights], nil) } == errAuthorizationSuccess
    }

    /// Tells macOS what the right means: an administrator has to agree. Root only. Without it
    /// macOS falls back to its rule for rights it does not know, which also asks for an administrator.
    static func define() -> Bool {
        var reference: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &reference) == errAuthorizationSuccess, let reference else { return false }
        defer { AuthorizationFree(reference, []) }
        let prompt = "Drive Manager wants to change this Mac's network settings." as CFString
        return AuthorizationRightSet(reference, right, kAuthorizationRuleAuthenticateAsAdmin as CFString, prompt, nil, nil) == errAuthorizationSuccess
    }

    static func remove() {
        var reference: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &reference) == errAuthorizationSuccess, let reference else { return }
        AuthorizationRightRemove(reference, right)
        AuthorizationFree(reference, [])
    }
}

// MARK: The helper itself

enum NetHelper {
    /// Raised when the app and the helper stop understanding each other.
    static let version = 1
    static let label = "com.joemattiello.drivemanager.network-helper"
    static let jobFile = "/Library/LaunchDaemons/\(label).plist"
    /// A copy of the app that only root can change. The helper runs from here, never from the
    /// app the user can replace.
    static let installed = "/Library/PrivilegedHelperTools/DriveManagerNetworkHelper.app"
    static let directory = "/Library/Application Support/DriveManager/Network"
    static let socket = "/var/run/\(label).sock"

    private static func command(_ arguments: String) -> String {
        let binary = Bundle.main.executablePath ?? CommandLine.arguments[0]
        return "'" + binary.replacingOccurrences(of: "'", with: "'\\''") + "' " + arguments
    }
    static var setupCommand: String { "sudo " + command("--network-helper-setup") }
    static var removeCommand: String { "sudo " + command("--network-helper-remove") }

    @discardableResult
    private static func launchctl(_ arguments: String...) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// Hands a folder and everything in it to root, and takes away everyone else's right to write.
    private static func lock(_ path: String) -> Bool {
        var paths = [path]
        if let all = FileManager.default.enumerator(atPath: path) { for case let item as String in all { paths.append(path + "/" + item) } }
        for p in paths {
            var info = stat()
            guard lstat(p, &info) == 0, lchown(p, 0, 0) == 0 else { return false }
            if info.st_mode & S_IFMT != S_IFLNK, chmod(p, info.st_mode & 0o755) != 0 { return false }
        }
        return true
    }

    /// The one-time step, as root (`sudo DriveManager --network-helper-setup`).
    static func setUp(owner: uid_t?) -> Bool {
        guard geteuid() == 0, let owner, owner != 0 else {
            print("Run this with sudo, from the account that uses Drive Manager."); return false
        }
        let bundle = Bundle.main.bundlePath
        guard bundle.hasSuffix(".app"), let executable = Bundle.main.executableURL?.lastPathComponent else {
            print("The helper is a copy of the Drive Manager app. Run this from the installed app, not from a bare build."); return false
        }
        let files = FileManager.default
        launchctl("bootout", "system/" + label)
        try? files.removeItem(atPath: installed)
        do {
            try files.createDirectory(atPath: (installed as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try files.copyItem(atPath: bundle, toPath: installed)
            try files.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            print("The helper could not be copied into place: \(error.localizedDescription)"); return false
        }
        // The folder above the state folder too, so nobody can swap the state folder for another.
        let above = (directory as NSString).deletingLastPathComponent
        guard lock(installed), lock(directory), lchown(above, 0, 0) == 0, chmod(above, 0o755) == 0 else {
            print("The helper's files could not be handed to root."); return false
        }
        // Keep the "paired Macs may ask" switch across an update of the helper.
        let configURL = URL(fileURLWithPath: directory + "/config.json")
        var config = (try? Data(contentsOf: configURL)).flatMap { try? JSONDecoder().decode(NetHelperConfig.self, from: $0) } ?? NetHelperConfig()
        config.owner = owner
        guard let data = try? JSONEncoder().encode(config), (try? data.write(to: configURL, options: .atomic)) != nil else {
            print("The helper's settings could not be saved."); return false
        }
        if !NetAuthorization.define() { print("Note: macOS did not record the right. It still asks for an administrator, with its standard wording.") }
        let job: [String: Any] = ["Label": label, "ProgramArguments": [installed + "/Contents/MacOS/" + executable, "--network-helper"],
                                  "RunAtLoad": true, "KeepAlive": true]
        guard let plist = try? PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0),
              (try? plist.write(to: URL(fileURLWithPath: jobFile), options: .atomic)) != nil,
              chown(jobFile, 0, 0) == 0, chmod(jobFile, 0o644) == 0,
              launchctl("bootstrap", "system", jobFile) else {
            print("The system job \(jobFile) could not be installed."); return false
        }
        print("Done. Drive Manager can now change network settings, each time with an administrator's approval and a countdown.")
        return true
    }

    /// Undoes `setUp`, as root. A change still waiting is put back first.
    static func removeCompletely() -> Bool {
        guard geteuid() == 0 else { print("Run this with sudo."); return false }
        launchctl("bootout", "system/" + label)
        let engine = NetChangeEngine(backend: SystemNetSettings(), directory: URL(fileURLWithPath: directory))
        if engine.pending != nil, !engine.revert(reason: "the helper is being removed") {
            print("A change is waiting and its old settings could not be put back. The helper stays installed. Try again.")
            launchctl("bootstrap", "system", jobFile)
            return false
        }
        let files = FileManager.default
        try? files.removeItem(atPath: jobFile)
        try? files.removeItem(atPath: installed)
        try? files.removeItem(atPath: directory)
        unlink(socket)
        NetAuthorization.remove()
        print("Done. The network helper is gone. Settings that were changed and kept stay as they are.")
        return true
    }

    /// Asks for an administrator password and runs the one-time step. False when declined.
    static func askAdministrator() -> Bool {
        let shell = command("--network-helper-setup \(getuid())")
        let script = "do shell script \"" + shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            + "\" with administrator privileges"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// Serves requests on a socket until the process ends. `rehearsal` is a folder that stands in
    /// for the Mac: its settings are a file there, and nothing real is read or changed.
    private static var timer: DispatchSourceTimer?

    /// Starts serving and returns. False when it could not start.
    static func start(rehearsal: String?, socket path: String? = nil) -> Bool {
        signal(SIGPIPE, SIG_IGN)
        let folder = URL(fileURLWithPath: rehearsal ?? directory)
        let backend: NetSettingsBackend = rehearsal == nil ? SystemNetSettings() : FileNetSettings(url: folder.appendingPathComponent("settings.json"), initial: .sample)
        if rehearsal == nil, geteuid() != 0 { print("The helper runs as root. Install it with: \(setupCommand)"); return false }
        let core = NetHelperCore(engine: NetChangeEngine(backend: backend, directory: folder), dryRun: rehearsal != nil, authorize: NetAuthorization.verify)
        let socketPath = path ?? (rehearsal.map { $0 + "/helper.sock" } ?? socket)
        guard let listener = NetHelperSocket.listen(socketPath) else { print("The helper could not open \(socketPath)."); return false }
        let queue = DispatchQueue(label: label)
        if core.engine.pending != nil { queue.sync { core.engine.log("STARTED with a change still waiting") } }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1)
        timer.setEventHandler { core.engine.expire() }
        timer.resume()
        Thread.detachNewThread {
            while true {
                let fd = accept(listener, nil, nil)
                if fd < 0 { if errno == EINTR { continue }; sleep(1); continue }
                DispatchQueue.global().async {
                    defer { close(fd) }
                    NetHelperSocket.timeout(fd, seconds: 10)
                    // Who is asking is settled before anything they send is read.
                    guard let peer = NetHelperSocket.peer(fd), queue.sync(execute: { core.answers(peer) }),
                          let line = NetHelperSocket.readLine(fd),
                          let request = try? JSONDecoder().decode(NetHelperRequest.self, from: line) else { return }
                    let reply = queue.sync { core.handle(request, peer: peer) }
                    if let data = try? JSONEncoder().encode(reply) { NetHelperSocket.writeLine(fd, data) }
                }
            }
        }
        self.timer = timer
        return true
    }
}
