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
}
