import XCTest
@testable import DriveManager

final class RemoteInventoryTests: XCTestCase {
    func testAnotherMacsDrivesGetIdsAndRoutesThatCannotCollideWithLocalOnes() throws {
        let volume = Volume(id: "disk4s1", name: "Archive", fs: "APFS", size: 10, disk: "disk4")
        let device = Device(id: "usb:1:2", model: "Dock", vendor: "", media: "HDD", bus: "USB", size: 10,
                            disks: ["disk4"], volumes: [volume], route: [Hop(id: "port:usb1", name: "USB-C 1")])
        let inventory = RemoteInventory(devices: [device], notes: ["usb:1:2": Note(nickname: "VAULT")])

        // What arrives is what was sent.
        let sent = try JSONDecoder().decode(RemoteInventory.self, from: JSONEncoder().encode(inventory))
        let shown = try XCTUnwrap(sent.devices(on: "MAC", named: "Studio").first)

        XCTAssertEqual(shown.id, "usb:1:2@MAC")
        XCTAssertEqual(shown.origin, "usb:1:2")
        XCTAssertEqual(shown.machineName, "Studio")
        XCTAssertEqual(shown.route.map(\.id), ["mac:MAC", "port:usb1@MAC"])
        XCTAssertEqual(shown.route.first?.name, "Studio")
        XCTAssertEqual(shown.volumes.first?.id, "disk4s1")
        XCTAssertEqual(shown.volumes.first?.busyKey, "disk4s1@MAC")
        XCTAssertEqual(volume.busyKey, "disk4s1")
        XCTAssertEqual(sent.notes[shown.origin ?? ""]?.nickname, "VAULT")
    }

    func testRackKeepsEachMacsPortsApart() {
        let local = Device(id: "a", model: "A", vendor: "", media: "SSD", bus: "USB", size: 1,
                           disks: ["disk4"], volumes: [], route: [Hop(id: "port:usb1", name: "USB-C 1")])
        let theirs = RemoteInventory(devices: [local]).devices(on: "MAC", named: "Studio")
        let tree = buildTree([local] + theirs)
        XCTAssertEqual(tree.map(\.id), ["port:usb1", "mac:MAC"])
        XCTAssertEqual(tree.last?.children.first?.id, "port:usb1@MAC")
        XCTAssertEqual(tree.last?.driveCount, 1)
    }
}
