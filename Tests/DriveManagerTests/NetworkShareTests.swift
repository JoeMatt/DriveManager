import XCTest
@testable import DriveManager

final class NetworkShareTests: XCTestCase {
    func testOnlyShareAddressesWithoutPasswordsAreAccepted() {
        XCTAssertNotNil(NetworkShares.parse(" smb://studio.lan/Media "))
        XCTAssertNotNil(NetworkShares.parse("nfs://nas.local/volume1/backups"))
        XCTAssertNotNil(NetworkShares.parse("afp://joe@nas.local/Music"))
        XCTAssertNil(NetworkShares.parse("https://example.com/share"))
        XCTAssertNil(NetworkShares.parse("smb://studio.lan"))
        XCTAssertNil(NetworkShares.parse("smb://joe:secret@studio.lan/Media"))
    }

    func testOneShareHasOneKeyHoweverItIsSpelled() {
        XCTAssertEqual(NetworkShares.key("SMB://joe@Studio.lan/Media/"), "smb://studio.lan/Media")
        XCTAssertEqual(NetworkShares.key("smb://studio.lan/Media"), NetworkShares.key("smb://guest@STUDIO.LAN/Media"))
    }

    func testExportsThatDifferByCaseOrPortAreDifferentShares() {
        XCTAssertNotEqual(NetworkShares.key("nfs://nas/exports/Media"), NetworkShares.key("nfs://nas/exports/media"))
        XCTAssertNotEqual(NetworkShares.key("smb://nas/Media"), NetworkShares.key("smb://nas:4450/Media"))
    }

    func testAServerWithoutAShareIsAServerAddress() {
        XCTAssertNotNil(NetworkShares.parseServer("smb://studio.local"))
        XCTAssertNotNil(NetworkShares.parseServer(" smb://joe@studio.local/ "))
        XCTAssertNil(NetworkShares.parseServer("smb://studio.local/Media"))
        XCTAssertNil(NetworkShares.parseServer("smb://joe:secret@studio.local"))
        XCTAssertNil(NetworkShares.parseServer("https://studio.local"))
    }

    func testAFoundServerBecomesAnAddressToOpen() {
        let smb = ShareBrowser.host(name: "Studio", type: "_smb._tcp.", hostName: "studio.local.", port: 445)
        XCTAssertEqual(smb?.url?.absoluteString, "smb://studio.local")
        let odd = ShareBrowser.host(name: "NAS", type: "_smb._tcp", hostName: "nas.local", port: 4450)
        XCTAssertEqual(odd?.url?.absoluteString, "smb://nas.local:4450")
        XCTAssertEqual(ShareBrowser.host(name: "NAS", type: "_afpovertcp._tcp.", hostName: "nas.local.", port: 548)?.scheme, "afp")
        XCTAssertNil(ShareBrowser.host(name: "Printer", type: "_ipp._tcp.", hostName: "printer.local.", port: 631))
        XCTAssertNil(ShareBrowser.host(name: "Ghost", type: "_smb._tcp.", hostName: "", port: 445))
    }

    func testWhereAShareServerListens() {
        let plain = ShareTarget("smb://joe@Studio.lan/Media")
        XCTAssertEqual(plain?.host, "Studio.lan")
        XCTAssertEqual(plain?.port, 445)
        XCTAssertNil(plain?.service)
        XCTAssertEqual(ShareTarget("nfs://nas.local/volume1")?.port, 2049)
        XCTAssertEqual(ShareTarget("afp://nas.local/Music")?.port, 548)
        XCTAssertEqual(ShareTarget("smb://nas.local:4450/Media")?.port, 4450)
        let bonjour = ShareTarget("smb://Joe's%20Studio._smb._tcp.local/Media")
        XCTAssertEqual(bonjour?.host, "Joe's Studio")
        XCTAssertEqual(bonjour?.service, "_smb._tcp")
        XCTAssertEqual(ShareTarget("smb://studio.lan/Media"), ShareTarget("smb://studio.lan/Backups"))
    }

    func testALostShareIsUnmountedOnlyAfterRepeatedMissesFromAServerThatAnswered() {
        func step(reachable: Bool = false, mounted: Bool = true, missed: Int = ShareProbe.misses, seen: Bool = true, offline: Bool = false, unmountLost: Bool = true) -> ShareStep {
            ShareProbe.step(reachable: reachable, mounted: mounted, missed: missed, seen: seen, offline: offline, unmountLost: unmountLost)
        }
        XCTAssertEqual(step(), .unmount)
        XCTAssertEqual(step(missed: ShareProbe.misses - 1), .nothing)
        XCTAssertEqual(step(seen: false), .nothing)
        XCTAssertEqual(step(unmountLost: false), .nothing)
        XCTAssertEqual(step(mounted: false), .nothing)
        XCTAssertEqual(step(reachable: true, missed: 0), .nothing)
    }

    func testAShareMountsAgainWhenItsServerComesBack() {
        XCTAssertEqual(ShareProbe.step(reachable: true, mounted: false, missed: 0, seen: false, offline: true, unmountLost: true), .mount)
        // Not mounted for another reason, such as a refused sign-in: the usual retries handle it.
        XCTAssertEqual(ShareProbe.step(reachable: true, mounted: false, missed: 0, seen: false, offline: false, unmountLost: true), .nothing)
    }

    func testARestartNoticeMatchesOnlySharesOnThatMac() {
        let names = ["studio.lan", "joes-mac-studio.local", "192.168.1.20", "joe's mac studio"]
        XCTAssertTrue(ShareHosts.matches("smb://joe@Studio.lan/Media", names: names))
        XCTAssertTrue(ShareHosts.matches("smb://192.168.1.20/Media", names: names))
        XCTAssertTrue(ShareHosts.matches("smb://studio.local/Media", names: names))
        XCTAssertTrue(ShareHosts.matches("smb://studio/Media", names: names))
        XCTAssertTrue(ShareHosts.matches("smb://Joe's%20Mac%20Studio._smb._tcp.local/Media", names: names))
        XCTAssertFalse(ShareHosts.matches("smb://nas.lan/Media", names: names))
        XCTAssertFalse(ShareHosts.matches("smb://192.168.1.21/Media", names: names))
        XCTAssertFalse(ShareHosts.matches("smb://192.example/Media", names: names))
        XCTAssertFalse(ShareHosts.matches("smb://NAS._smb._tcp.local/Media", names: names))
    }

    func testAShareIsNamedByItsLastPathPart() {
        XCTAssertEqual(NetworkShares.name("smb://studio.lan/Media"), "Media")
        XCTAssertEqual(NetworkShares.name("nfs://nas.local/volume1/backups"), "backups")
    }

    func testBonjourNumbersAreSetAsideWhenComparingNames() {
        XCTAssertEqual(ShareHosts.base("studio-2"), "studio")
        XCTAssertEqual(ShareHosts.base("joes-mac-studio-12"), "joes-mac-studio")
        XCTAssertEqual(ShareHosts.base("joes-mac-studio"), "joes-mac-studio")
        XCTAssertEqual(ShareHosts.base("-2"), "-2")
        let names = ["studio-2.local", "192.168.1.20", "studio"]
        XCTAssertTrue(ShareHosts.sameMac("smb://studio.local/Media", names: names))
        XCTAssertTrue(ShareHosts.sameMac("smb://Studio-3.local/Media", names: names))
        XCTAssertFalse(ShareHosts.sameMac("smb://nas.local/Media", names: names))
        XCTAssertFalse(ShareHosts.sameMac("smb://192.168.1.21/Media", names: names))
    }

    func testAShareFollowsItsMacToANewName() {
        let names = ["studio-2.local", "studio.lan", "192.168.1.20", "fd00::1", "studio"]
        XCTAssertEqual(ShareHosts.replacement(for: "smb://joe@studio.local/Media", names: names), "smb://joe@studio-2.local/Media")
        XCTAssertEqual(ShareHosts.replacement(for: "smb://old.lan/Media", names: names), "smb://studio.lan/Media")
        XCTAssertEqual(ShareHosts.replacement(for: "smb://10.0.0.9/Media", names: names), "smb://studio-2.local/Media")
        XCTAssertEqual(ShareHosts.replacement(for: "smb://studio.local:4450/Media", names: ["192.168.1.20"]), "smb://192.168.1.20:4450/Media")
        XCTAssertNil(ShareHosts.replacement(for: "smb://Studio-2.local/Media", names: names))
        XCTAssertNil(ShareHosts.replacement(for: "smb://studio.local/Media", names: ["studio"]))
        XCTAssertTrue(ShareHosts.knows("smb://Studio-2.local./Media", names: names))
        XCTAssertFalse(ShareHosts.knows("smb://studio.local/Media", names: names))
        // studio.lan makes the old name look like this Mac, but the Mac no longer has it.
        XCTAssertTrue(ShareHosts.matches("smb://studio.local/Media", names: names))
    }

    func testSharesSavedBeforePairedMacsWereTrackedStillLoad() throws {
        let old = try JSONDecoder().decode(NetworkShare.self, from: Data(#"{"url":"smb://studio.local/Media","auto":true}"#.utf8))
        XCTAssertNil(old.machine)
        XCTAssertEqual(old.id, "smb://studio.local/Media")
    }
}
