import XCTest
@testable import DriveManager

// Made-up Macs on documentation address ranges.
final class NetworkLanTests: XCTestCase {
    private func mac(_ id: String, _ links: [(String, NetKind, String, String?)], firewall: Bool? = true) -> LanMachine {
        var s = NetworkSnapshot(hostName: id)
        s.interfaces = links.enumerated().map { n, l in
            NetInterface(id: "en\(n)", name: l.0, kind: l.1, up: true, active: true, addresses: [NetAddress(ip: l.2, prefix: 24)], order: n + 1, router: l.3, primary: n == 0)
        }
        s.firewall.on = firewall
        return LanMachine(id: id, name: id, snapshot: s)
    }

    func testMacsAreGroupedByTheNetworkTheyShare() {
        let machines = [
            mac("local", [("Ethernet", .ethernet, "192.0.2.20", "192.0.2.1"), ("Wi-Fi", .wifi, "192.0.2.31", "192.0.2.1")]),
            mac("laptop", [("Wi-Fi", .wifi, "192.0.2.44", "192.0.2.1"), ("Dock", .ethernet, "198.51.100.5", nil)]),
            LanMachine(id: "old", name: "old", status: "Update it.")
        ]
        let networks = LanMap.networks(machines)
        XCTAssertEqual(networks.map(\.subnet), ["192.0.2.0/24", "198.51.100.0/24"])
        XCTAssertEqual(networks[0].members.map(\.id), ["local/en0", "local/en1", "laptop/en0"])
        XCTAssertEqual(networks[0].router, "192.0.2.1")
        XCTAssertEqual(networks[1].members.map(\.address), ["198.51.100.5"])

        let findings = LanMap.findings(machines)
        XCTAssertEqual(findings.map(\.id), ["twice:local:192.0.2.0/24"])
        XCTAssertEqual(findings[0].interfaces, ["local/en0", "local/en1"])
    }

    func testTheSameNumbersBehindDifferentRoutersAreDifferentNetworks() {
        let networks = LanMap.networks([mac("home", [("Ethernet", .ethernet, "192.0.2.20", "192.0.2.1")]),
                                        mac("away", [("Ethernet", .ethernet, "192.0.2.21", "192.0.2.254")])])
        XCTAssertEqual(networks.map(\.id), ["192.0.2.0/24|192.0.2.1", "192.0.2.0/24|192.0.2.254"])
    }

    func testAnAddressUsedTwiceAndAFirewallThatIsOffAreCalledOut() {
        let findings = LanMap.findings([mac("one", [("Ethernet", .ethernet, "192.0.2.20", "192.0.2.1")]),
                                        mac("two", [("Ethernet", .ethernet, "192.0.2.20", "192.0.2.1")], firewall: false)])
        XCTAssertEqual(findings.map(\.id), ["duplicate:192.0.2.20", "firewall-off:two"])
        XCTAssertTrue(findings.allSatisfy(\.serious))
    }

    func testWhatIsSentToAPairedMacArrivesAndToleratesANewerSender() throws {
        let sent = RemoteNetwork(snapshot: .sample, activity: .sample)
        let got = try JSONDecoder().decode(RemoteNetwork.self, from: JSONEncoder().encode(sent))
        XCTAssertEqual(got.snapshot, sent.snapshot)
        XCTAssertEqual(got.activity, sent.activity)
        // No activity, and a kind of interface this version has not heard of.
        var json = try XCTUnwrap(String(data: JSONEncoder().encode(RemoteNetwork(snapshot: .sample, activity: nil)), encoding: .utf8))
        json = json.replacingOccurrences(of: "\"kind\":\"wifi\"", with: "\"kind\":\"satellite\"")
        let newer = try JSONDecoder().decode(RemoteNetwork.self, from: Data(json.utf8))
        XCTAssertNil(newer.activity)
        XCTAssertEqual(newer.snapshot.interface("en1")?.kind, .other)
        XCTAssertEqual(LanMap.networks(LanMachine.sample).first?.members.count, 3)
    }
}
