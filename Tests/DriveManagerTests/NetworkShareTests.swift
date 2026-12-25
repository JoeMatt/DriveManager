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
}
