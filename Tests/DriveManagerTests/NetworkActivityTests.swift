import XCTest
@testable import DriveManager

// Made-up programs and addresses (documentation ranges) in the shape `nettop -L 1 -x -n` prints.
final class NetworkActivityTests: XCTestCase {
    static let nettop = """
    time,,interface,state,bytes_in,bytes_out,rx_dupe,rx_ooo,re-tx,rtt_avg,rcvsize,tx_win,tc_class,tc_mgt,cc_algo,P,C,R,W,arch,
    21:48:05.206143,launchd.1,,,0,0,0,0,0,,,,,,,,,,,,
    21:48:05.202590,tcp4 *:22<->*:*,,Listen,,,,,,,,,,-,cubic,-,-,-,-,so,
    21:48:05.202591,tcp6 *.22<->*.*,,Listen,,,,,,,,,,-,cubic,-,-,-,-,so,
    21:48:05.202501,tcp4 127.0.0.1:8021<->*:*,lo0,Listen,,,,,,,,,,-,cubic,-,-,-,-,so,
    21:48:05.202479,tcp6 ::1.8021<->*.*,lo0,Listen,,,,,,,,,,-,cubic,-,-,-,-,so,
    21:48:05.201000,Example.Helper.812,,,103021,415578,0,0,7967,,,,,,,,,,,,
    21:48:05.201993,tcp4 192.0.2.20:50233<->198.51.100.9:5223,en0,Established,103021,415578,0,0,7967,5.97 ms,131072,193536,RD,-,cubic,-,-,-,-,ch,
    21:48:05.204543,tcp6 fe80::aa%en0.50961<->fe80::bb%en0.56303,en0,Established,111,222,0,0,0,4.47 ms,131072,7168,BE,-,cubic,-,-,-,-,so,
    21:48:05.201848,udp4 192.0.2.20:63534<->*:*,en1,,0,4590,,,,,786896,,BE,,,,,,,so,
    21:48:05.201849,udp4 *:5353<->*:*,,,10,20,,,,,786896,,BE,,,,,,,so,
    21:48:05.201850,udp4 *:*<->*:*,,,,,,,,,,,,,,,,,,so,
    21:48:05.201851,quic4 192.0.2.20:52323<->198.51.100.40:443,en0,,900,100,,,,,,,,,,,,,,so,
    21:48:05.201000,Example.Helper.813,,,5,6,0,0,0,,,,,,,,,,,,
    21:48:05.201849,tcp4 192.0.2.20:8080<->*:*,en0,Listen,,,,,,,,,,-,cubic,-,-,-,-,so,
    21:48:05.201000,idle.900,,,0,0,0,0,0,,,,,,,,,,,,
    """

    private func activity(_ text: String = NetworkActivityTests.nettop) -> NetActivity {
        NetActivity(processes: NetworkActivityParse.nettop(text) { pid in pid == 1 ? ("launchd", "/sbin/launchd", true) : nil })
    }

    func testProcessesAndTheirSockets() throws {
        let p = activity().processes
        XCTAssertEqual(p.map(\.pid), [1, 812, 813, 900])
        XCTAssertEqual(p.map(\.name), ["launchd", "Example.Helper", "Example.Helper", "idle"])
        XCTAssertTrue(p[0].system)
        XCTAssertEqual(p[0].sockets.count, 4)
        XCTAssertEqual(p[1].rx, 103021)
        XCTAssertEqual(p[1].tx, 415578)

        let tcp = p[1].sockets[0]
        XCTAssertEqual([tcp.proto, tcp.local, tcp.remote, tcp.interface, tcp.state], ["tcp", "192.0.2.20", "198.51.100.9", "en0", "Established"])
        XCTAssertEqual([tcp.localPort, tcp.remotePort], [50233, 5223])
        XCTAssertEqual(tcp.rx, 103021)
        XCTAssertTrue(tcp.connected)
        // IPv6: the port follows the last dot, and the interface scope is dropped.
        let six = p[1].sockets[1]
        XCTAssertEqual([six.local, six.remote], ["fe80::aa", "fe80::bb"])
        XCTAssertEqual([six.localPort, six.remotePort], [50961, 56303])
        XCTAssertEqual(p[1].sockets[5].proto, "quic")
        XCTAssertEqual(p[1].sockets[5].remotePort, 443)
    }

    func testWhatCountsAsListeningAndWhoCanReachIt() {
        let apps = activity().apps
        // The one others can reach comes first; idle has no sockets and is left out.
        XCTAssertEqual(apps.map(\.name), ["Example.Helper", "launchd"])
        let helper = apps[0]
        XCTAssertEqual(helper.pids, [812, 813])
        // UDP 63534 is an outgoing socket's port, not a service; the unbound UDP socket is nothing.
        XCTAssertEqual(helper.ports.map(\.id), ["udp/5353/anyNetwork", "tcp/8080/oneAddress"])
        XCTAssertEqual(helper.ports.first?.label, "5353 UDP Bonjour")
        XCTAssertEqual(helper.connections.count, 3)
        XCTAssertEqual(helper.rx, 103026)
        // IPv4 and IPv6 sockets on one port are one port; loopback ones come last.
        XCTAssertEqual(apps[1].ports.map(\.id), ["tcp/22/anyNetwork", "tcp/8021/thisMac"])
        XCTAssertEqual(apps[1].openPorts.map(\.label), ["22 SSH"])
        XCTAssertEqual(activity().socketCount, 11)
        XCTAssertEqual(activity().connectionCount, 3)
    }

    func testTheLogSaysWhatCameAndWent() {
        let before = activity()
        let later = Self.nettop
            .replacingOccurrences(of: "21:48:05.201993,tcp4 192.0.2.20:50233<->198.51.100.9:5223,en0,Established,103021,415578,0,0,7967,5.97 ms,131072,193536,RD,-,cubic,-,-,-,-,ch,\n", with: "")
            .replacingOccurrences(of: "21:48:05.201849,tcp4 192.0.2.20:8080<->*:*,en0,Listen,,,,,,,,,,-,cubic,-,-,-,-,so,",
                                  with: "21:48:05.201849,tcp4 *:9090<->*:*,,Listen,,,,,,,,,,-,cubic,-,-,-,-,so,\n21:48:05.3,tcp4 192.0.2.20:50999<->198.51.100.77:443,en1,Established,1,2,0,0,0,1 ms,1,1,BE,-,cubic,-,-,-,-,so,")
        let events = NetworkActivityParse.events(from: before, to: activity(later), next: 7)
        XCTAssertEqual(events.map(\.id), [7, 8, 9, 10])
        XCTAssertEqual(events.map(\.kind), [.listening, .opened, .closed, .stopped])
        XCTAssertEqual(events.map(\.pid), [813, 813, 812, 813])
        XCTAssertEqual(events[0].text, "port 9090, any network")
        XCTAssertEqual(events[1].text, "TCP 198.51.100.77:443 over en1")
        XCTAssertEqual(events[2].text, "TCP 198.51.100.9:5223 over en0 · 103 kB in, 416 kB out")
        XCTAssertEqual(events[3].text, "port 8080 HTTP, one address")
        // Nothing changed, nothing logged.
        XCTAssertTrue(NetworkActivityParse.events(from: before, to: before, next: 1).isEmpty)
    }

    func testEndpoints() {
        XCTAssertEqual(NetworkActivityParse.endpoint("*:*", v6: false).address, "*")
        XCTAssertNil(NetworkActivityParse.endpoint("*.*", v6: true).port)
        XCTAssertEqual(NetworkActivityParse.endpoint("::1.8021", v6: true).address, "::1")
        XCTAssertEqual(NetworkActivityParse.endpoint("2001:db8::5.443", v6: true).port, 443)
    }

    func testTheSampleSurvivesBeingSent() throws {
        let sent = try JSONDecoder().decode(NetActivity.self, from: JSONEncoder().encode(NetActivity.sample))
        XCTAssertEqual(sent, NetActivity.sample)
        XCTAssertEqual(NetActivity.sample.apps.first { $0.name == "Example Notes" }?.pids, [1310, 1311])
    }
}
