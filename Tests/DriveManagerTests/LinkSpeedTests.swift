import XCTest
@testable import DriveManager

final class LinkSpeedTests: XCTestCase {
    private func bytes(_ hex: String) -> Data {
        var out = Data(), s = Substring(hex)
        while s.count >= 2 { out.append(UInt8(s.prefix(2), radix: 16)!); s = s.dropFirst(2) }
        return out
    }

    // BOS descriptors read from real devices.
    func testASuperSpeedDeviceSaysFiveGigabits() {
        // VIA Labs USB 3.0 hub, and the same answer from its USB 2 half.
        XCTAssertEqual(UsbCapability.maxBps(bos: bytes("050f2a0003071002020000000a1003000e000104e700141004005cf3ee30d5074925b001802d79434c30")), 5e9)
        XCTAssertEqual(UsbCapability.maxBps(bos: bytes("050f2a0003071002060000000a1003000e000104e700141004005cf3ee30d5074925b001802d79434c30")), 5e9)
    }

    func testAUSB2OnlyDeviceNamesNoSpeed() {
        // An iPad: a USB 2.0 extension and a container id, nothing faster.
        XCTAssertNil(UsbCapability.maxBps(bos: bytes("050f280002071002020000001c1005000a374ce4762347c9880e1ac31513476f2e00913edc041800")))
        XCTAssertNil(UsbCapability.maxBps(bos: Data()))
        XCTAssertNil(UsbCapability.maxBps(bos: bytes("050f0500")))
    }

    func testASuperSpeedPlusDeviceSaysTenGigabits() {
        // Built from the USB 3.2 layout: SuperSpeed, then SuperSpeedPlus with a 5 and a 10 Gb/s sublink pair.
        let ssp = "1c100a00" + "03000000" + "0011" + "0000" + "30000500" + "b0000500" + "31000a00" + "b1000a00"
        XCTAssertEqual(UsbCapability.maxBps(bos: bytes("050f2b0002" + "0a1003000e00010a0000" + ssp)), 10e9)
        // Cut short: what is whole still counts, and nothing reads past the end.
        XCTAssertEqual(UsbCapability.maxBps(bos: bytes("050f2b0002" + "0a1003000e00010a0000" + String(ssp.prefix(30)))), 5e9)
    }

    private func drive(link: Double?, max: Double?, media: String = "SSD", hubs: [Hop] = [], portMax: Double? = nil) -> Device {
        Device(id: "usb:x", model: "Enclosure", vendor: "", media: media, bus: "USB", linkBps: link, maxLinkBps: max, size: 1,
               disks: ["disk4"], volumes: [], route: [Hop(id: "port:tb1", name: "Thunderbolt port 1", maxBps: portMax)] + hubs)
    }

    func testAUSB3DriveLinkedAtUSB2IsFlaggedAsCableOrPort() throws {
        let f = try XCTUnwrap(LinkAdvisor.finding(for: drive(link: 480e6, max: 5e9, media: "HDD")))
        XCTAssertEqual(f.cause, .cableOrPort)
        XCTAssertTrue(f.confirmed)
        XCTAssertEqual(f.title, "Linked at 480 Mb/s, supports 5 Gb/s")
        XCTAssertTrue(f.advice.contains("charging cables"))
    }

    func testAPortKnownToBeFasterPointsAtTheCable() throws {
        let f = try XCTUnwrap(LinkAdvisor.finding(for: drive(link: 5e9, max: 10e9, portMax: 10e9)))
        XCTAssertEqual(f.cause, .cableOrPort)
        XCTAssertFalse(f.confirmed)
        XCTAssertTrue(f.advice.contains("suspect the cable first"))
        XCTAssertTrue(f.advice.contains("speed test"))
    }

    func testAPortThatCannotGoFasterIsNamed() throws {
        let f = try XCTUnwrap(LinkAdvisor.finding(for: drive(link: 5e9, max: 10e9, portMax: 5e9)))
        XCTAssertEqual(f.cause, .port)
        XCTAssertTrue(f.advice.contains("Thunderbolt port 1 tops out at 5 Gb/s"))
    }

    func testNothingIsSaidWhenTheLinkMatchesTheDrive() {
        XCTAssertNil(LinkAdvisor.finding(for: drive(link: 10e9, max: 10e9)))
        XCTAssertNil(LinkAdvisor.finding(for: drive(link: 5e9, max: nil)))       // the drive does not say
        XCTAssertNil(LinkAdvisor.finding(for: drive(link: nil, max: 10e9)))
        var gone = drive(link: 480e6, max: 5e9); gone.connected = false
        XCTAssertNil(LinkAdvisor.finding(for: gone))
    }

    func testAHardDiskOnAFiveGigabitLinkIsNotHeldBack() {
        XCTAssertNil(LinkAdvisor.finding(for: drive(link: 5e9, max: 10e9, media: "HDD")))
    }

    func testAMeasuredSpeedDecidesWhetherTheLinkMatters() throws {
        let d = drive(link: 5e9, max: 10e9)
        // 150 MB/s is far below what 5 Gb/s carries: the disk inside is the slow part.
        XCTAssertNil(LinkAdvisor.finding(for: d, note: Note(readMBs: 150, writeMBs: 140)))
        let f = try XCTUnwrap(LinkAdvisor.finding(for: d, note: Note(readMBs: 420, writeMBs: 400)))
        XCTAssertTrue(f.confirmed)
        XCTAssertTrue(f.advice.contains("Measured 420 MB/s, about all a 5 Gb/s link carries."))
        // Measured on a faster link before it was moved.
        let moved = try XCTUnwrap(LinkAdvisor.finding(for: d, note: Note(readMBs: 900)))
        XCTAssertTrue(moved.advice.contains("It measured 900 MB/s before"))
    }

    func testASlowHubIsNamed() throws {
        let slow = Hop(id: "hub:1", name: "VIA Labs USB3.0 Hub", linkBps: 5e9, maxBps: 5e9)
        let f = try XCTUnwrap(LinkAdvisor.finding(for: drive(link: 5e9, max: 10e9, hubs: [slow], portMax: 10e9)))
        XCTAssertEqual(f.cause, .hub)
        XCTAssertTrue(f.advice.hasPrefix("VIA Labs USB3.0 Hub tops out at 5 Gb/s."))

        // The drive links to a fast hub at full speed, but the hub reaches the Mac at half of it.
        let starved = Hop(id: "hub:2", name: "Dock", linkBps: 5e9, maxBps: 10e9)
        let g = try XCTUnwrap(LinkAdvisor.finding(for: drive(link: 10e9, max: 10e9, hubs: [starved])))
        XCTAssertEqual(g.cause, .hub)
        XCTAssertEqual(g.linkBps, 5e9)
        XCTAssertTrue(g.advice.hasPrefix("Dock is linked at 5 Gb/s."))

        // At USB 2 speed behind a USB 3 hub, the hub's USB 2 half is all that shows: no one piece is blamed.
        let half = Hop(id: "hub:4", name: "VIA Labs USB2.0 Hub", linkBps: 480e6, maxBps: 5e9)
        let u = try XCTUnwrap(LinkAdvisor.finding(for: drive(link: 480e6, max: 5e9, hubs: [half])))
        XCTAssertEqual(u.cause, .cableOrPort)
        XCTAssertTrue(u.advice.hasPrefix("It reaches the Mac at USB 2 speed through VIA Labs USB2.0 Hub."))

        // A fast hub linked fast, and only the drive's own cable is slow.
        let fast = Hop(id: "hub:3", name: "Dock", linkBps: 10e9, maxBps: 10e9)
        let h = try XCTUnwrap(LinkAdvisor.finding(for: drive(link: 5e9, max: 10e9, hubs: [fast])))
        XCTAssertEqual(h.cause, .cableOrPort)
        XCTAssertTrue(h.advice.hasPrefix("The drive links to Dock at 5 Gb/s."))
    }

    func testTheScanCarriesWhatTheDriveAndThePortSay() throws {
        let bos = bytes("050f160002071002020000000a1003000e00010a0000")
        let disk = RawDisk(bsd: "disk9", mediaName: "Enclosure", size: 1024, ancestors: [
            RawAncestor(cls: "IOUSBHostDevice", name: "Enclosure", props: ["UsbLinkSpeed": NSNumber(value: 480_000_000), UsbCapability.bosKey: bos, "USB Serial Number": "A1"]),
            RawAncestor(cls: "AppleUSB20XHCIARMPort", name: "usb-drd0-port-hs", props: [UsbCapability.portMaxKey: 10e9]),
            RawAncestor(cls: "AppleARMIODevice", name: "usb-drd0", props: [:])
        ])
        let d = try XCTUnwrap(HardwareScanner.devices(from: [disk]).first)
        XCTAssertEqual(d.linkBps, 480e6)
        XCTAssertEqual(d.maxLinkBps, 5e9)
        XCTAssertEqual(d.route.first?.maxBps, 10e9)
        XCTAssertEqual(LinkAdvisor.finding(for: d)?.cause, .cableOrPort)

        // A paired Mac sends the same fields, so the finding shows for its drives too.
        let sent = try JSONDecoder().decode(RemoteInventory.self, from: JSONEncoder().encode(RemoteInventory(devices: [d])))
        let shown = try XCTUnwrap(sent.devices(on: "MAC", named: "Studio").first)
        XCTAssertEqual(LinkAdvisor.finding(for: shown)?.title, "Linked at 480 Mb/s, supports 5 Gb/s")
        XCTAssertTrue(LinkAdvisor.finding(for: shown)?.advice.hasPrefix("Thunderbolt port 1 can do 10 Gb/s") == true)
    }
}
