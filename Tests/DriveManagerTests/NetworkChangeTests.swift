import XCTest
@testable import DriveManager

/// Changing network settings: every address and name here is made up, and nothing real is run.
final class NetworkChangeTests: XCTestCase {
    private var folder: URL!
    private var clock = Date(timeIntervalSince1970: 1_000_000)

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("dm-net-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        clock = Date(timeIntervalSince1970: 1_000_000)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func backend() -> FileNetSettings { FileNetSettings(url: folder.appendingPathComponent("settings.json"), initial: .sample) }
    private func engine(_ backend: FileNetSettings) -> NetChangeEngine {
        NetChangeEngine(backend: backend, directory: folder, now: { [unowned self] in self.clock })
    }

    // MARK: Reading networksetup

    func testReadsServiceInfo() {
        let dhcp = NetSettingsParse.info("DHCP Configuration\nIP address: 192.0.2.20\nSubnet mask: 255.255.255.0\nRouter: 192.0.2.1\nClient ID: \nIPv6: Automatic\nIPv6 IP address: none\n")
        XCTAssertEqual(dhcp.method, "dhcp")
        XCTAssertEqual(dhcp.router, "192.0.2.1")
        let manual = NetSettingsParse.info("Manual Configuration\nIP address: 198.51.100.7\nSubnet mask: 255.255.0.0\nRouter: 198.51.100.1\n")
        XCTAssertEqual(manual.method, "manual")
        XCTAssertEqual(manual.ip, "198.51.100.7")
        XCTAssertEqual(manual.mask, "255.255.0.0")
        XCTAssertEqual(NetSettingsParse.info("Manually Using DHCP Router Configuration\nIP address: 192.0.2.9\n").method, "Manually Using DHCP Router Configuration")
        XCTAssertEqual(NetSettingsParse.info("").method, "unknown")
    }

    func testReadsListsAndRoutes() {
        XCTAssertEqual(NetSettingsParse.list("There aren't any DNS Servers set on Ethernet.\n"), [])
        XCTAssertEqual(NetSettingsParse.list("192.0.2.53\n2001:db8::53\n"), ["192.0.2.53", "2001:db8::53"])
        XCTAssertEqual(NetSettingsParse.routes("There are no additional IPv4 routes on Ethernet.\n"), [])
        XCTAssertEqual(NetSettingsParse.routes("198.51.100.0 255.255.255.0 192.0.2.1\n"), [NetStaticRoute(destination: "198.51.100.0", mask: "255.255.255.0", gateway: "192.0.2.1")])
        XCTAssertTrue(NetSettingsParse.enabled("Enabled\n"))
        XCTAssertFalse(NetSettingsParse.enabled("Disabled\n"))
    }

    // MARK: Plans

    private let everyChange: [NetChange] = [
        .serviceOrder(["Wi-Fi", "Ethernet"]), .serviceEnabled(service: "Ethernet", on: false), .dhcp(service: "Wi-Fi"),
        .manual(service: "Ethernet", ip: "192.0.2.20", mask: "255.255.255.0", router: "192.0.2.1"),
        .dns(service: "Ethernet", servers: ["192.0.2.53"]), .searchDomains(service: "Ethernet", domains: ["example.com"]),
        .routes(service: "Ethernet", routes: [NetStaticRoute(destination: "198.51.100.0", mask: "255.255.255.0", gateway: "192.0.2.1")]),
        .firewallOn(false), .firewallStealth(true), .firewallBlockAll(true)
    ]

    func testEveryChangeCanBePutBackExactly() {
        for change in everyChange {
            XCTAssertEqual(NetChangePlan.problems(change, current: .sample), [], change.title)
            guard let inverse = NetChangePlan.inverse(of: change, in: .sample) else { return XCTFail("no way back for \(change.title)") }
            let changed = NetSettings.sample.applying(change)
            XCTAssertNotEqual(changed, .sample, change.title)
            XCTAssertEqual(changed.applying(inverse), .sample, change.title)
        }
    }

    func testCommandsAreSeparateArguments() {
        XCTAssertEqual(NetChangePlan.commands(for: .dns(service: "Thunderbolt Bridge", servers: [])),
                       [NetCommand(tool: .networksetup, arguments: ["-setdnsservers", "Thunderbolt Bridge", "empty"])])
        XCTAssertEqual(NetChangePlan.commands(for: .manual(service: "Ethernet", ip: "192.0.2.20", mask: "255.255.255.0", router: "192.0.2.1")).first?.arguments,
                       ["-setmanual", "Ethernet", "192.0.2.20", "255.255.255.0", "192.0.2.1"])
        XCTAssertEqual(NetChangePlan.commands(for: .firewallOn(false)), [NetCommand(tool: .firewall, arguments: ["--setglobalstate", "off"])])
        XCTAssertEqual(NetCommand(tool: .networksetup, arguments: ["-setdhcp", "Thunderbolt Bridge"]).text, "networksetup -setdhcp \"Thunderbolt Bridge\"")
    }

    func testRefusals() {
        func refused(_ change: NetChange, _ context: NetChangeContext = NetChangeContext(), in settings: NetSettings = .sample) -> Bool {
            !NetChangePlan.problems(change, current: settings, context: context).isEmpty
        }
        XCTAssertTrue(refused(.dhcp(service: "Nope")))
        XCTAssertTrue(refused(.dhcp(service: "-setdhcp")))
        XCTAssertTrue(refused(.dhcp(service: "Ethernet")), "already DHCP")
        XCTAssertTrue(refused(.serviceOrder(["Wi-Fi"])))
        XCTAssertTrue(refused(.serviceOrder(["Wi-Fi", "Wi-Fi"])))
        XCTAssertTrue(refused(.manual(service: "Ethernet", ip: "192.0.2.300", mask: "255.255.255.0", router: "192.0.2.1")))
        XCTAssertTrue(refused(.manual(service: "Ethernet", ip: "192.0.2.20", mask: "255.0.255.0", router: "192.0.2.1")))
        XCTAssertTrue(refused(.manual(service: "Ethernet", ip: "192.0.2.20", mask: "255.255.255.0", router: "198.51.100.1")))
        XCTAssertTrue(refused(.manual(service: "Ethernet", ip: "192.0.2.255", mask: "255.255.255.0", router: "192.0.2.1")))
        XCTAssertTrue(refused(.manual(service: "Ethernet", ip: "192.0.2.20", mask: "255.255.255.0", router: "")))
        XCTAssertTrue(refused(.manual(service: "Ethernet", ip: "192.0.2.44", mask: "255.255.255.0", router: "192.0.2.1"), NetChangeContext(taken: ["192.0.2.44": "laptop"])))
        XCTAssertTrue(refused(.dns(service: "Ethernet", servers: ["not-an-address"])))
        XCTAssertFalse(refused(.dns(service: "Ethernet", servers: ["2001:db8::53"])))
        XCTAssertTrue(refused(.searchDomains(service: "Ethernet", domains: ["bad domain"])))
        XCTAssertTrue(refused(.routes(service: "Ethernet", routes: [NetStaticRoute(destination: "198.51.100.7", mask: "255.255.255.0", gateway: "192.0.2.1")])))
        // A service set up some other way is left alone, because it could not be put back.
        var odd = NetSettings.sample
        odd.services["Ethernet"]?.method = "BOOTP Configuration"
        XCTAssertTrue(refused(.dhcp(service: "Ethernet"), in: odd))
        // A firewall that could not be read is not changed.
        var blind = NetSettings.sample
        blind.firewallOn = nil
        XCTAssertTrue(refused(.firewallOn(false), in: blind))
    }

    func testAPairedMacMayNotCutTheOtherOff() {
        let off = NetChange.serviceEnabled(service: "Ethernet", on: false)
        let alone = NetChangeContext(remote: true, connected: ["Ethernet"], primary: "Ethernet")
        XCTAssertFalse(NetChangePlan.problems(off, current: .sample, context: alone).isEmpty)
        XCTAssertTrue(NetChangePlan.problems(off, current: .sample, context: NetChangeContext(remote: true, connected: ["Ethernet", "Wi-Fi"])).isEmpty)
        // At the Mac itself it is allowed, with a warning.
        let local = NetChangeContext(connected: ["Ethernet"], primary: "Ethernet")
        XCTAssertTrue(NetChangePlan.problems(off, current: .sample, context: local).isEmpty)
        XCTAssertFalse(NetChangePlan.warnings(off, current: .sample, context: local).isEmpty)
    }

    func testWordsBecomeChanges() {
        XCTAssertEqual(NetChangeWords.parse(["first", "Wi-Fi"], settings: .sample).changes, [.serviceOrder(["Wi-Fi", "Ethernet"])])
        XCTAssertEqual(NetChangeWords.parse(["dns", "Ethernet", "none"], settings: .sample).changes, [.dns(service: "Ethernet", servers: [])])
        XCTAssertEqual(NetChangeWords.parse(["blockall", "on"], settings: .sample).changes, [.firewallBlockAll(true)])
        XCTAssertNotNil(NetChangeWords.parse(["routes", "Ethernet", "198.51.100.0"], settings: .sample).problem)
        XCTAssertNotNil(NetChangeWords.parse(["explode"], settings: .sample).problem)
    }

    func testTheSheetOnlyAsksForWhatChanged() {
        var draft = NetServiceDraft(service: "Wi-Fi", settings: .sample)
        XCTAssertEqual(draft.changes(service: "Wi-Fi", settings: .sample), [])
        draft.dns = "192.0.2.53 192.0.2.54"
        draft.first = true
        draft.enabled = false
        XCTAssertEqual(draft.changes(service: "Wi-Fi", settings: .sample),
                       [.dns(service: "Wi-Fi", servers: ["192.0.2.53", "192.0.2.54"]), .serviceOrder(["Wi-Fi", "Ethernet"]), .serviceEnabled(service: "Wi-Fi", on: false)])
        draft = NetServiceDraft(service: "Wi-Fi", settings: .sample)
        draft.manual = false
        XCTAssertEqual(draft.changes(service: "Wi-Fi", settings: .sample), [.dhcp(service: "Wi-Fi")])
    }

    // MARK: The countdown

    private let dns = NetChange.dns(service: "Ethernet", servers: ["192.0.2.53"])

    func testAChangeNobodyKeepsIsUndone() {
        let b = backend(), e = engine(b)
        XCTAssertNotNil(e.apply([dns], context: NetChangeContext(), seconds: 60).pending)
        XCTAssertEqual(b.read().services["Ethernet"]?.dns, ["192.0.2.53"])
        XCTAssertFalse(e.apply([.firewallOn(false)], context: NetChangeContext(), seconds: 60).problems.isEmpty, "one change at a time")
        clock += 59
        e.expire()
        XCTAssertNotNil(e.pending)
        XCTAssertEqual(e.remaining, 1)
        clock += 1
        e.expire()
        XCTAssertNil(e.pending)
        XCTAssertEqual(b.read(), .sample)
    }

    func testAKeptChangeStaysAndCanBeUndoneLater() {
        let b = backend(), e = engine(b)
        let pending = e.apply([dns, .serviceOrder(["Wi-Fi", "Ethernet"])], context: NetChangeContext(), seconds: 60).pending
        XCTAssertFalse(e.confirm("someone else's"))
        XCTAssertTrue(e.confirm(pending?.id ?? ""))
        clock += 600
        e.expire()
        XCTAssertEqual(b.read().order, ["Wi-Fi", "Ethernet"])
        let undo = e.undoLast(context: NetChangeContext(), seconds: 60).pending
        XCTAssertEqual(b.read(), .sample)
        XCTAssertTrue(e.confirm(undo?.id ?? ""))
        XCTAssertEqual(b.read(), .sample)
    }

    func testKeepingTooLateDoesNotWork() {
        let e = engine(backend())
        let pending = e.apply([dns], context: NetChangeContext(), seconds: 60).pending
        clock += 61
        XCTAssertFalse(e.confirm(pending?.id ?? ""))
    }

    func testAChangeIsUndoneAfterTheHelperRestarts() {
        let b = backend()
        XCTAssertNotNil(engine(b).apply([dns], context: NetChangeContext(), seconds: 60).pending)
        // The helper, or the whole Mac, went down and came back after the countdown.
        clock += 300
        let restarted = engine(b)
        XCTAssertNotNil(restarted.pending)
        restarted.expire()
        XCTAssertNil(restarted.pending)
        XCTAssertEqual(b.read(), .sample)
    }

    func testAChangeThatFailsHalfWayIsRolledBack() {
        let b = backend(), e = engine(b)
        b.failing = "-ordernetworkservices Wi-Fi"
        let result = e.apply([dns, .serviceOrder(["Wi-Fi", "Ethernet"])], context: NetChangeContext(), seconds: 60)
        XCTAssertNil(result.pending)
        XCTAssertFalse(result.problems.isEmpty)
        XCTAssertNil(e.pending)
        XCTAssertEqual(b.read(), .sample)
    }

    func testPuttingBackIsRetriedUntilItWorks() {
        let b = backend(), e = engine(b)
        XCTAssertNotNil(e.apply([dns], context: NetChangeContext(), seconds: 60).pending)
        b.failing = "-setdnsservers Ethernet empty"
        clock += 60
        e.expire()
        XCTAssertEqual(e.pending?.failedReverts, 1)
        XCTAssertFalse(e.confirm(e.pending?.id ?? ""), "a change being put back cannot be kept")
        clock += 1
        e.expire()
        XCTAssertEqual(e.pending?.failedReverts, 1, "not before 5 seconds have passed")
        b.failing = nil
        clock += 5
        e.expire()
        XCTAssertNil(e.pending)
        XCTAssertEqual(b.read(), .sample)
    }

    // MARK: Who may ask

    func testTheHelperAnswersOnlyItsOwnerAndOnlyWithApproval() {
        let core = NetHelperCore(engine: engine(backend()), dryRun: false, authorize: { $0 == Data([1]) })
        core.config.owner = 501
        let apply = NetHelperRequest(op: "apply", changes: [dns])
        XCTAssertFalse(core.handle(NetHelperRequest(op: "status"), peer: 502).ok, "another user")
        XCTAssertTrue(core.handle(NetHelperRequest(op: "status"), peer: 501).ok)
        XCTAssertFalse(core.handle(apply, peer: 501).ok, "no approval")
        var approved = apply
        approved.auth = Data([1])
        approved.seconds = 5
        let reply = core.handle(approved, peer: 501)
        XCTAssertTrue(reply.ok)
        XCTAssertEqual(reply.status.remaining, 30, "never under 30 seconds on a real Mac")
        XCTAssertTrue(core.handle(NetHelperRequest(op: "revert"), peer: 501).ok, "undoing needs no approval")
    }

    /// The whole answer to a paired Mac, through a real socket to a helper that serves a pretend Mac.
    func testAPairedMacCanOnlySettleItsOwnChange() throws {
        // A short path: a socket's path has a small limit.
        let place = "/tmp/dmnet-test-\(getpid())"
        try? FileManager.default.removeItem(atPath: place)
        try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: place) }
        XCTAssertTrue(NetHelper.start(rehearsal: place))
        let client = NetHelperClient(socket: place + "/helper.sock")
        let picture = { (settings: NetSettings.sample, snapshot: NetworkSnapshot.sample) }
        let ask = RemoteNetChange(changes: [dns])
        XCTAssertFalse(RemoteNetServing.apply(ask, from: "laptop", taken: [:], client: client, picture: picture).ok, "switched off")
        XCTAssertEqual(client.send(NetHelperRequest(op: "allowRemote", allow: true))?.status.remoteAllowed, true)

        // A change made at the Mac itself is not a paired Mac's to keep or undo.
        XCTAssertEqual(client.send(NetHelperRequest(op: "apply", changes: [dns]))?.ok, true)
        XCTAssertFalse(RemoteNetServing.settle("confirm", id: nil, from: "laptop", client: client).ok)
        XCTAssertFalse(RemoteNetServing.settle("revert", id: nil, from: "laptop", client: client).ok)
        XCTAssertFalse(RemoteNetServing.apply(ask, from: "laptop", taken: [:], client: client, picture: picture).ok, "one change at a time")
        XCTAssertEqual(client.send(NetHelperRequest(op: "revert"))?.ok, true)

        // Its own change it may keep, and another paired Mac may not.
        let applied = RemoteNetServing.apply(ask, from: "laptop", taken: [:], client: client, picture: picture)
        XCTAssertTrue(applied.ok)
        XCTAssertEqual(applied.status?.pending?.from, "laptop")
        XCTAssertFalse(RemoteNetServing.settle("confirm", id: nil, from: "old-mini", client: client).ok)
        XCTAssertFalse(RemoteNetServing.settle("confirm", id: "not-this-one", from: "laptop", client: client).ok)
        XCTAssertTrue(RemoteNetServing.settle("confirm", id: applied.status?.pending?.id, from: "laptop", client: client).ok)

        // An address another paired Mac holds is refused by this Mac's own check.
        let clash = RemoteNetChange(changes: [.manual(service: "Ethernet", ip: "192.0.2.44", mask: "255.255.255.0", router: "192.0.2.1")])
        XCTAssertFalse(RemoteNetServing.apply(clash, from: "laptop", taken: ["192.0.2.44": "old-mini"], client: client, picture: picture).ok)
    }

    func testPairedMacsAreRefusedUntilSwitchedOn() {
        let core = NetHelperCore(engine: engine(backend()), dryRun: false, authorize: { $0 == Data([1]) })
        core.config.owner = 501
        let remote = NetHelperRequest(op: "apply", changes: [dns], context: NetChangeContext(remote: true, connected: ["Ethernet", "Wi-Fi"]))
        XCTAssertFalse(core.handle(remote, peer: 501).ok)
        XCTAssertFalse(core.handle(NetHelperRequest(op: "allowRemote", allow: true), peer: 501).ok, "switching it on needs approval")
        XCTAssertTrue(core.handle(NetHelperRequest(op: "allowRemote", allow: true, auth: Data([1])), peer: 501).status.remoteAllowed)
        XCTAssertTrue(core.handle(remote, peer: 501).ok)
        // The switch survives a restart of the helper.
        XCTAssertTrue(NetHelperCore(engine: engine(backend()), dryRun: false, authorize: { _ in false }).config.remoteAllowed)
    }
}
