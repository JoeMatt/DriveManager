import XCTest
@testable import DriveManager

final class MakerTests: XCTestCase {
    func testMakersAreReadFromModelNumbers() {
        XCTAssertEqual(DriveMaker.of(model: "ST8000DM004-2CX188")?.name, "Seagate")
        XCTAssertEqual(DriveMaker.of(model: "WDC WD40EFRX-68N32N0")?.name, "WD")
        XCTAssertEqual(DriveMaker.of(model: "WD80EMAZ")?.name, "WD")
        XCTAssertEqual(DriveMaker.of(model: "HGST HUH721212ALE600")?.name, "HGST")
        XCTAssertEqual(DriveMaker.of(model: "TOSHIBA MG08ACA16TE")?.name, "Toshiba")
        XCTAssertEqual(DriveMaker.of(model: "Samsung SSD 860 EVO 1TB")?.name, "Samsung")
        XCTAssertEqual(DriveMaker.of(model: "CT1000MX500SSD1")?.name, "Crucial")
    }

    func testAnUnknownModelHasNoMaker() {
        XCTAssertNil(DriveMaker.of(model: ""))
        XCTAssertNil(DriveMaker.of(model: "STORAGE DEVICE"))
        XCTAssertNil(DriveMaker.of(model: "empty"))
    }
}
