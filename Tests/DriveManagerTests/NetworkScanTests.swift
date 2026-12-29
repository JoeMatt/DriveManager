import XCTest
@testable import DriveManager

// Every address and name here is made up: the IP ranges are the ones kept for documentation
// (RFC 5737 and RFC 3849), and the MAC addresses are locally administered.
final class NetworkScanTests: XCTestCase {
    static let ifconfig = """
    lo0: flags=8049<UP,LOOPBACK,RUNNING,MULTICAST> mtu 16384
    \toptions=1203<RXCSUM,TXCSUM,TXSTATUS,SW_TIMESTAMP>
    \tinet 127.0.0.1 netmask 0xff000000
    \tinet6 ::1 prefixlen 128 
    \tinet6 fe80::1%lo0 prefixlen 64 scopeid 0x1 
    gif0: flags=8010<POINTOPOINT,MULTICAST> mtu 1280
    en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
    \toptions=567<RXCSUM,TXCSUM,VLAN_MTU,TSO4,TSO6,AV,CHANNEL_IO>
    \tether 02:00:00:00:00:01
    \tinet6 fe80::aa%en0 prefixlen 64 secured scopeid 0x15 
    \tinet 192.0.2.20 netmask 0xffffff00 broadcast 192.0.2.255
    \tnd6 options=201<PERFORMNUD,DAD>
    \tmedia: autoselect (1000baseT <full-duplex,flow-control>)
    \tstatus: active
    en1: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
    \tether 02:00:00:00:00:02
    \tinet 192.0.2.31 netmask 0xffffff00 broadcast 192.0.2.255
    \tmedia: autoselect
    \tstatus: active
    en2: flags=8963<UP,BROADCAST,SMART,RUNNING,PROMISC,SIMPLEX,MULTICAST> mtu 9000
    \tether 02:00:00:00:00:03
    \tmedia: autoselect <full-duplex>
    \tstatus: inactive
    bridge0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 9000
    \tether 02:00:00:00:00:04
    \tConfiguration:
    \t\tid 0:0:0:0:0:0 priority 0 hellotime 0 fwddelay 0
    \tmember: en2 flags=3<LEARNING,DISCOVER>
    \t        ifmaxaddr 0 port 13 priority 0 path cost 0
    \tmedia: <unknown type>
    \tstatus: inactive
    en8: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
    \tether 02:00:00:00:00:05
    \tinet 169.254.10.20 netmask 0xffff0000 broadcast 169.254.255.255
    \tmedia: autoselect (10GbaseT <full-duplex>)
    \tstatus: active
    awdl0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
    \tether 02:00:00:00:00:06
    \tinet6 fe80::bb%awdl0 prefixlen 64 scopeid 0x13 
    \tstatus: active
    utun0: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1500
    \tinet6 fe80::cc%utun0 prefixlen 64 scopeid 0x17 
    utun4: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1280
    \tinet 198.51.100.7 --> 198.51.100.7 netmask 0xffffffff
    """
    static let ports = """

    Hardware Port: Ethernet
    Device: en0
    Ethernet Address: 02:00:00:00:00:01

    Hardware Port: Wi-Fi
    Device: en1
    Ethernet Address: 02:00:00:00:00:02

    Hardware Port: Thunderbolt 1
    Device: en2
    Ethernet Address: 02:00:00:00:00:03

    Hardware Port: Thunderbolt Bridge
    Device: bridge0
    Ethernet Address: 02:00:00:00:00:04

    Hardware Port: USB 10G LAN
    Device: en8
    Ethernet Address: 02:00:00:00:00:05
    """
    static let order = """
    An asterisk (*) denotes that a network service is disabled.
    (1) Ethernet
    (Hardware Port: Ethernet, Device: en0)

    (2) Wi-Fi
    (Hardware Port: Wi-Fi, Device: en1)

    (3) Lab adapter
    (Hardware Port: USB 10G LAN, Device: en8)

    (*) Thunderbolt Bridge
    (Hardware Port: Thunderbolt Bridge, Device: bridge0)

    (4) Office
    (Hardware Port: com.example.vpn, Device: )
    """
    static let routes = """
    Routing tables

    Internet:
    Destination        Gateway            Flags               Netif Expire
    default            192.0.2.1          UGScg                 en0       
    default            192.0.2.1          UGScIg                en1       
    127                127.0.0.1          UCS                   lo0       
    192.0.2            link#21            UCS                   en0      !
    192.0.2.1          2:0:0:0:0:9        UHLWIir               en0   1183
    198.51.100.0/24    198.51.100.7       UGSc                utun4       

    Internet6:
    Destination                             Gateway                                 Flags               Netif Expire
    default                                 fe80::%utun0                            UGcIg               utun0       
    2001:db8::/32                           link#21                                 UC                    en0       
    fe80::%en0/64                           link#21                                 UCI                   en0       
    ff02::%en0/16                           ::1                                     UmCI                  en0       
    """
    static let dns = """
    DNS configuration

    resolver #1
      nameserver[0] : 192.0.2.1
      nameserver[1] : 192.0.2.53
      if_index : 21 (en0)
      flags    : Request A records

    resolver #2
      domain   : local
      options  : mdns

    DNS configuration (for scoped queries)

    resolver #1
      nameserver[0] : 192.0.2.1
      if_index : 21 (en0)

    resolver #2
      nameserver[0] : 192.0.2.1
      if_index : 18 (en1)
    """
    static let counters = """
    Name       Mtu   Network       Address            Ipkts Ierrs     Ibytes    Opkts Oerrs     Obytes  Coll
    lo0        16384 <Link#1>                        784630     0 7466013182   784630     0 7466013182     0
    lo0        16384 127           127.0.0.1         784630     -   7466013182   784630     -   7466013182     -
    en0        1500  <Link#21>   02:00:00:00:00:01  5710     0     789520     5818     0    5609211     0
    gif0*      1280  <Link#2>                             0     0          0        0     0          0     0
    """
    static let firewall = """
    Firewall is enabled. (State = 1)
    Firewall stealth mode is off
    Firewall has block all state set to disabled.
    """
    static let filters = """
    2 extension(s)
    --- com.apple.system_extension.driver_extension (Go to 'System Settings > General > Login Items & Extensions > Driver Extensions' to modify these system extension(s))
    enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
    *\t*\tABCDE12345\tcom.example.driver (1.0/1)\tExample Driver\t[activated enabled]
    --- com.apple.system_extension.network_extension (Go to 'System Settings > General > Login Items & Extensions > Network Extensions' to modify these system extension(s))
    enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
    *\t*\tABCDE12345\tcom.example.filter (2.1/7)\tExample Filter\t[activated enabled]
    \t\tABCDE12345\tcom.example.old (1.0/1)\tOld Filter\t[terminated waiting to uninstall on reboot]
    """
    static let vpns = """
    Available network connection services in the current set (*=enabled):
    * (Disconnected)   11111111-2222-3333-4444-555555555555 IPSec              "Office"                         [IPSec]
    * (Connected)      AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE VPN (com.example.vpn) "Home"                       [VPN:com.example.vpn]
    """

    private func snapshot(firewall: String = NetworkScanTests.firewall, routes: String = NetworkScanTests.routes) -> NetworkSnapshot {
        NetworkParse.assemble(hostName: "office-mac", ifconfig: Self.ifconfig, ports: Self.ports, order: Self.order, routes: routes, dns: Self.dns,
                              counters: Self.counters, owners: ["utun0": 540, "utun4": 812], vpns: Self.vpns, firewall: firewall, filters: Self.filters,
                              methods: ["Ethernet": "DHCP"]) { pid in pid == 540 ? ("identityservicesd", true) : ("Example VPN", false) }
    }

    func testInterfacesAreReadWithTheirAddressesLinkAndNames() throws {
        let s = snapshot()
        let en0 = try XCTUnwrap(s.interface("en0"))
        XCTAssertEqual(en0.name, "Ethernet")
        XCTAssertEqual(en0.kind, .ethernet)
        XCTAssertEqual(en0.mac, "02:00:00:00:00:01")
        XCTAssertEqual(en0.linkBps, 1e9)
        XCTAssertEqual(en0.v4, [NetAddress(ip: "192.0.2.20", prefix: 24)])
        XCTAssertEqual(en0.subnets, ["192.0.2.0/24"])
        XCTAssertEqual(en0.router, "192.0.2.1")
        XCTAssertEqual(en0.dns, ["192.0.2.1", "192.0.2.53"])
        XCTAssertEqual(en0.method, "DHCP")
        XCTAssertEqual(en0.order, 1)
        XCTAssertTrue(en0.primary)
        XCTAssertEqual(en0.rxBytes, 789520)
        XCTAssertEqual(en0.txBytes, 5609211)
        XCTAssertEqual(s.interface("lo0")?.rxBytes, 7466013182)

        let wifi = try XCTUnwrap(s.interface("en1"))
        XCTAssertEqual(wifi.kind, .wifi)
        XCTAssertFalse(wifi.primary)
        XCTAssertEqual(wifi.router, "192.0.2.1")
        XCTAssertEqual(s.interface("en8")?.linkBps, 1e10)
        XCTAssertEqual(s.interface("en8")?.name, "Lab adapter")
        XCTAssertEqual(s.interface("bridge0")?.members, ["en2"])
        XCTAssertEqual(s.interface("bridge0")?.serviceOff, true)
        XCTAssertEqual(s.interface("en2")?.kind, .thunderbolt)
        XCTAssertEqual(s.interface("awdl0")?.kind, .system)
        XCTAssertEqual(s.interface("gif0")?.up, false)
    }

    func testWhatIsShownWhere() {
        let s = snapshot()
        XCTAssertEqual(s.links.map(\.id), ["en0", "en1", "en8"])
        // A tunnel with a real address is shown; one with only a link-local address is counted.
        XCTAssertEqual(s.tunnels.map(\.id), ["utun4"])
        XCTAssertEqual(s.tunnels.first?.owner, "Example VPN")
        XCTAssertEqual(s.tunnels.first?.addresses.first?.peer, "198.51.100.7")
        XCTAssertNil(s.tunnels.first?.addresses.first?.subnet)
        XCTAssertEqual(s.systemTunnels.map(\.id), ["utun0"])
        // A bridge's member port is not listed again beside the bridge.
        XCTAssertEqual(s.idle.map(\.id), ["bridge0"])
    }

    func testRoutesLeaveOutTheNeighbourCacheAndLinkLocalNoise() {
        let r = NetworkParse.routes(Self.routes)
        XCTAssertEqual(r.filter { !$0.v6 }.map(\.destination), ["default", "default", "127", "192.0.2", "198.51.100.0/24"])
        XCTAssertEqual(r.filter(\.v6).map(\.destination), ["2001:db8::/32"])
        XCTAssertEqual(r.filter { $0.isDefault && !$0.scoped }.map(\.interface), ["en0"])
    }

    func testFirewallVpnsAndExtensions() {
        let s = snapshot()
        XCTAssertEqual(s.firewall.on, true)
        XCTAssertEqual(s.firewall.stealth, false)
        XCTAssertEqual(s.firewall.blockAll, false)
        XCTAssertEqual(s.firewall.filters, [NetFilter(id: "com.example.filter", name: "Example Filter", active: true), NetFilter(id: "com.example.old", name: "Old Filter", active: false)])
        XCTAssertEqual(s.vpns.map(\.name), ["Office", "Home"])
        XCTAssertEqual(s.vpns.map(\.type), ["IPSec", "com.example.vpn"])
        XCTAssertEqual(s.vpns.map(\.connected), [false, true])

        let off = NetworkParse.firewall("Firewall is disabled. (State = 0)\nFirewall stealth mode is on\nFirewall has block all state set to enabled.")
        XCTAssertEqual(off.on, false)
        XCTAssertEqual(off.stealth, true)
        XCTAssertEqual(off.blockAll, true)
        XCTAssertNil(NetworkParse.firewall("").on)
    }

    func testTwoLinksOnOneNetworkAreCalledOut() throws {
        let s = snapshot()
        let f = try XCTUnwrap(s.findings.first { $0.id == "same-network:192.0.2.0/24" })
        XCTAssertEqual(f.interfaces, ["en0", "en1"])
        XCTAssertTrue(f.title.contains("Ethernet and Wi-Fi"))
        XCTAssertTrue(f.detail.contains("office-mac-2"))
        // A service that got no address from DHCP is called out too.
        XCTAssertNotNil(s.findings.first { $0.id == "self-assigned:en8" })
        XCTAssertNil(s.findings.first { $0.id == "firewall-off" })
    }

    func testFirewallOffAndATunnelThatTakesEverything() {
        let routes = Self.routes.replacingOccurrences(of: "default            192.0.2.1          UGScg                 en0", with: "default            198.51.100.7       UGScg               utun4")
        let s = snapshot(firewall: "Firewall is disabled. (State = 0)", routes: routes)
        XCTAssertEqual(s.findings.first { $0.id == "firewall-off" }?.serious, true)
        XCTAssertEqual(s.primary?.id, "utun4")
        XCTAssertNotNil(s.findings.first { $0.id == "default-tunnel:utun4" })
    }

    func testTheSampleAndTheSnapshotSurviveBeingSent() throws {
        let sent = try JSONDecoder().decode(NetworkSnapshot.self, from: JSONEncoder().encode(NetworkSnapshot.sample))
        XCTAssertEqual(sent, NetworkSnapshot.sample)
        XCTAssertEqual(NetworkSnapshot.sample.findings.map(\.id), ["same-network:192.0.2.0/24"])
    }

    func testAddresses() {
        XCTAssertEqual(NetAddress(ip: "198.51.100.77", prefix: 26).subnet, "198.51.100.64/26")
        XCTAssertNil(NetAddress(ip: "2001:db8::1", prefix: 64, v6: true).subnet)
        XCTAssertTrue(NetAddress(ip: "169.254.3.4", prefix: 16).linkLocal)
        XCTAssertTrue(NetAddress(ip: "FE80::1", prefix: 64, v6: true).linkLocal)
        XCTAssertNil(IPv4.value("300.1.1.1"))
    }
}
