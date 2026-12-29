import XCTest
@testable import DriveManager

/// The bundle ids and file names here were read from installed copies of the apps.
final class DongleAppTests: XCTestCase {
    private func kind(_ prefix: String) -> DongleKind { DongleKind.all.first { $0.prefix == prefix }! }

    /// Looks a kind's app up on a pretend Mac that has the given bundle ids and files.
    private func find(_ prefix: String, ids: [String: String] = [:], files: Set<String> = []) -> String? {
        kind(prefix).app(byBundleID: { ids[$0].map { URL(fileURLWithPath: $0) } },
                         folders: ["/Applications"], exists: { files.contains($0) })?.path
    }

    func testELicenserIsFoundByItsSyncrosoftBundleID() {
        let path = "/Somewhere/License Control Center.app"
        XCTAssertEqual(find("elicenser", ids: ["com.Syncrosoft.LCC": path]), path)
    }

    func testELicenserIsFoundUnderEitherFileName() {
        for name in ["License Control Center", "eLicenser Control Center"] {
            let path = "/Applications/\(name).app"
            XCTAssertEqual(find("elicenser", files: [path]), path)
        }
    }

    func testILokIsFoundByItsBundleID() {
        let path = "/Somewhere/iLok License Manager.app"
        XCTAssertEqual(find("ilok", ids: ["com.paceap.eden.iLokLicenseManager": path]), path)
    }

    func testNothingInstalledFindsNothing() {
        for k in DongleKind.all { XCTAssertNil(find(k.prefix)) }
    }
}
