import XCTest
import SwiftUI
@testable import DriveManager

final class PhysicalInventoryTests: XCTestCase {
    func testDiskImagesWithoutAnInterconnectStayOutOfPhysicalInventory() {
        let disks = [
            rawDisk("disk8", parent: "AppleDiskImageDevice"),
            rawDisk("disk9", parent: "IOHDIXController"),
            rawDisk("disk10", parent: "IOUSBHostDevice")
        ]
        XCTAssertEqual(HardwareScanner.devices(from: disks).flatMap(\.disks), ["disk10"])
    }

    func testDiskImagesAreListedOnTheirOwnPortWhenAskedFor() {
        // Two images with the same name and size stay two entries, so ejecting one leaves the other.
        let disks = [rawDisk("disk8", parent: "AppleDiskImageDevice"), rawDisk("disk9", parent: "AppleDiskImageDevice"), rawDisk("disk10", parent: "IOUSBHostDevice")]
        let all = HardwareScanner.devices(from: disks, includeImages: true)
        XCTAssertEqual(all.map(\.disks), [["disk8"], ["disk9"], ["disk10"]])
        XCTAssertEqual(all.first?.bus, diskImageBus)
        XCTAssertEqual(all.first?.route.map(\.id), ["port:images"])
    }

    func testRememberedImagesAreRemovedWhilePhysicalDrivesAndNotesAreRetained() {
        let image = device(id: "disk:Apple Disk Image:1024", model: "Apple Disk Image", bus: "?")
        let physical = device(id: "disk:USB Flash Drive:1024", model: "USB Flash Drive", bus: "?")
        let misleadingName = device(id: "usb:vendor:serial", model: "Apple Disk Image", bus: "USB")
        var file = NotesFile(
            notes: [image.id: Note(nickname: "Old image")],
            lastSeen: [image.id: image, physical.id: physical, misleadingName.id: misleadingName]
        )

        file.removeLegacyDiskImages()

        XCTAssertEqual(Set(file.lastSeen.keys), Set([physical.id, misleadingName.id]))
        XCTAssertEqual(file.notes[image.id]?.nickname, "Old image")
    }

    func testShiftClickOrderFollowsTheWallColumns() {
        let a = device(id: "a", model: "A", bus: "USB"), b = device(id: "b", model: "B", bus: "Internal"), c = device(id: "c", model: "C", bus: "USB")
        let order = displayOrder([a, b, c], wall: true) { Bucket(order: $0.bus == "USB" ? 0 : 1, label: $0.bus, color: .clear) }
        XCTAssertEqual(order, ["a", "c", "b"])
    }

    private func rawDisk(_ id: String, parent: String) -> RawDisk {
        RawDisk(bsd: id, mediaName: "Media", size: 1024,
                ancestors: [RawAncestor(cls: parent, name: parent, props: [:])])
    }

    private func device(id: String, model: String, bus: String) -> Device {
        Device(id: id, model: model, vendor: "", media: "?", bus: bus, size: 1024,
               disks: ["disk8"], volumes: [], route: [])
    }
}
