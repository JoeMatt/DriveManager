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

    private func drive(link: Double?, max: Double?, media: String = "SSD", hubs: [Hop] = [], cable: Double? = nil) -> Device {
        Device(id: "usb:x", model: "Enclosure", vendor: "", media: media, bus: "USB", linkBps: link, maxLinkBps: max, size: 1,
               disks: ["disk4"], volumes: [], route: [Hop(id: "port:tb1", name: "Thunderbolt port 1", cableBps: cable)] + hubs)
    }

    func testAUSB3DriveLinkedAtUSB2IsFlaggedAsCableOrPort() throws {
        let f = try XCTUnwrap(LinkAdvisor.finding(for: drive(link: 480e6, max: 5e9, media: "HDD")))
        XCTAssertEqual(f.cause, .cableOrPort)
        XCTAssertTrue(f.confirmed)
        XCTAssertEqual(f.title, "Linked at 480 Mb/s, supports 5 Gb/s")
        XCTAssertTrue(f.advice.contains("charging cables"))
    }

    func testACableThatSaysItIsSlowIsNamed() throws {
        // The e-marker of a charging cable: USB 2 only.
        let f = try XCTUnwrap(LinkAdvisor.finding(for: drive(link: 480e6, max: 10e9, cable: 480e6)))
        XCTAssertEqual(f.cause, .cable)
        XCTAssertTrue(f.advice.hasPrefix("The cable in Thunderbolt port 1 is rated for USB 2 only, by its own chip. Use one rated for 10 Gb/s."))
        // It bounds a hub and everything behind it too.
        let hub = Hop(id: "hub:1", name: "Dock", linkBps: 5e9, maxBps: 10e9)
        let behind = try XCTUnwrap(LinkAdvisor.finding(for: drive(link: 5e9, max: 10e9, hubs: [hub], cable: 5e9)))
        XCTAssertEqual(behind.cause, .cable)
        XCTAssertFalse(behind.advice.contains("tops out"))
        // A hub that is just as slow is named with it: a faster cable alone would not help.
        let slowHub = Hop(id: "hub:2", name: "Old Hub", linkBps: 5e9, maxBps: 5e9)
        let both = try XCTUnwrap(LinkAdvisor.finding(for: drive(link: 5e9, max: 10e9, hubs: [slowHub], cable: 5e9)))
        XCTAssertEqual(both.cause, .cable)
        XCTAssertTrue(both.advice.contains("Old Hub tops out at 5 Gb/s too"))
    }

    func testACableRatedFasterIsCleared() throws {
        let f = try XCTUnwrap(LinkAdvisor.finding(for: drive(link: 5e9, max: 10e9, cable: 10e9)))
        XCTAssertEqual(f.cause, .cableOrPort)
        XCTAssertFalse(f.confirmed)
        XCTAssertTrue(f.advice.hasPrefix("The cable is rated for 10 Gb/s, so its rating is not the limit."))
        XCTAssertTrue(f.advice.contains("speed test"))
    }

    func testCableRatingsAreReadFromTheEMarker() {
        // Cable identities read on a Mac Studio: a 40 Gb/s cable, and a 10 Gb/s one.
        XCTAssertEqual(UsbCapability.cableBps(vdos: ["c220001c", "00000000", "10030d08", "43200845"].map(bytes)), 40e9)
        XCTAssertEqual(UsbCapability.cableBps(vdos: ["c220001c", "ba000000", "10030500", "52200821"].map(bytes)), 10e9)
        XCTAssertEqual(UsbCapability.cableBps(vdos: ["c220001c", "00000000", "10030500", "40200821"].map(bytes)), 480e6)
        XCTAssertNil(UsbCapability.cableBps(vdos: ["c220001c", "00000000", "10030500"].map(bytes)))
    }

    // The Mac Studio's port 2: a Thunderbolt hub with a Samsung X5 on it, all at 40 Gb/s.
    private let studio = [
        Thunderbolt.Node(vendor: "Other World Computing", model: "Thunderbolt Hub", parent: nil, link: TBLink(name: "Other World Computing Thunderbolt Hub", linkBps: 40e9, maxBps: 40e9)),
        Thunderbolt.Node(vendor: "SAMSUNG ELECTRONICS CO., LTD", model: "Portable SSD X5", parent: 0, link: TBLink(name: "SAMSUNG ELECTRONICS CO., LTD Portable SSD X5", linkBps: 40e9, maxBps: 40e9))
    ]

    func testThunderboltSpeedsAreDecoded() {
        XCTAssertEqual(Thunderbolt.maxBps(speeds: 12, widths: 2), 40e9)   // Thunderbolt 3 and 4
        XCTAssertEqual(Thunderbolt.maxBps(speeds: 14, widths: 2), 80e9)   // Thunderbolt 5
        XCTAssertEqual(Thunderbolt.maxBps(speeds: 8, widths: 1), 10e9)
        XCTAssertNil(Thunderbolt.maxBps(speeds: 0, widths: 0))
    }

    func testADriveGetsTheThunderboltLinksOnItsWay() {
        XCTAssertEqual(Thunderbolt.path(in: studio, matching: "Samsung Portable SSD X5 nvme:S41Y").map(\.name), ["Other World Computing Thunderbolt Hub", "SAMSUNG ELECTRONICS CO., LTD Portable SSD X5"])
        // A USB drive on the hub: only the hub's link is certain.
        XCTAssertEqual(Thunderbolt.path(in: studio, matching: "SanDisk Extreme 55AE usb:SanDisk:3231").map(\.name), ["Other World Computing Thunderbolt Hub"])
        XCTAssertEqual(Thunderbolt.path(in: [], matching: "anything"), [])
        // Two devices from one maker: the model decides, not the maker's name on the one further down.
        let acme = [
            Thunderbolt.Node(vendor: "Acme", model: "Drive One", parent: nil, link: TBLink(name: "Acme Drive One", linkBps: 40e9, maxBps: 40e9)),
            Thunderbolt.Node(vendor: "Acme", model: "Drive Two", parent: 0, link: TBLink(name: "Acme Drive Two", linkBps: 20e9, maxBps: 40e9))
        ]
        XCTAssertEqual(Thunderbolt.path(in: acme, matching: "Acme Drive One").map(\.name), ["Acme Drive One"])
        XCTAssertEqual(Thunderbolt.path(in: acme, matching: "Acme Drive Two").count, 2)

        let disk = RawDisk(bsd: "disk9", mediaName: "Samsung Portable SSD X5", size: 1024, ancestors: [
            RawAncestor(cls: "IONVMeController", name: "IONVMeController", props: ["Serial Number": "S41Y"]),
            RawAncestor(cls: "AppleARMIODevice", name: "apciec1", props: [:])
        ])
        let d = HardwareScanner.devices(from: [disk], thunderbolt: [2: studio]).first
        XCTAssertEqual(d?.bus, "Thunderbolt")
        XCTAssertEqual(d?.tbLinks?.count, 2)
        XCTAssertNil(d.flatMap { LinkAdvisor.finding(for: $0) })
    }

    func testASlowThunderboltLinkIsFlagged() throws {
        var d = Device(id: "nvme:x", model: "Samsung Portable SSD X5", vendor: "", media: "SSD", bus: "Thunderbolt", size: 1, disks: ["disk9"], volumes: [], route: [])
        d.tbLinks = [TBLink(name: "Dock", linkBps: 40e9, maxBps: 40e9), TBLink(name: "Samsung X5", linkBps: 20e9, maxBps: 40e9)]
        let f = try XCTUnwrap(LinkAdvisor.finding(for: d))
        XCTAssertEqual(f.title, "Thunderbolt link at 20 Gb/s, supports 40 Gb/s")
        XCTAssertTrue(f.advice.hasPrefix("The Thunderbolt link to Samsung X5 runs below what both ends support."))
        // A disk measured well under what 20 Gb/s carries is not held back by it.
        XCTAssertNil(LinkAdvisor.finding(for: d, note: Note(readMBs: 500)))
        // Hard disks, and a far end that does not state its speeds, are left alone.
        d.media = "HDD"
        XCTAssertNil(LinkAdvisor.finding(for: d))
        d.media = "SSD"; d.tbLinks = [TBLink(name: "Old", linkBps: 20e9, maxBps: nil)]
        XCTAssertNil(LinkAdvisor.finding(for: d))
    }

    func testASlowThunderboltLinkIsNotBlamedWhenAnotherCapsThePath() throws {
        var d = Device(id: "nvme:y", model: "Enclosure SSD", vendor: "", media: "SSD", bus: "Thunderbolt", size: 1, disks: ["disk9"], volumes: [], route: [])
        // The dock could link at 40 Gb/s, but the enclosure behind it tops out at 20 Gb/s anyway.
        d.tbLinks = [TBLink(name: "Dock", linkBps: 20e9, maxBps: 40e9), TBLink(name: "Enclosure", linkBps: 20e9, maxBps: 20e9)]
        XCTAssertNil(LinkAdvisor.finding(for: d, note: Note(readMBs: 1300)))
        // At 10 Gb/s the dock's link is below what the path could carry, up to the enclosure's 20 Gb/s.
        d.tbLinks = [TBLink(name: "Dock", linkBps: 10e9, maxBps: 40e9), TBLink(name: "Enclosure", linkBps: 20e9, maxBps: 20e9)]
        let f = try XCTUnwrap(LinkAdvisor.finding(for: d, note: Note()))
        XCTAssertEqual(f.title, "Thunderbolt link at 10 Gb/s, supports 20 Gb/s")
        XCTAssertTrue(f.advice.contains("Dock"))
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
        let f = try XCTUnwrap(LinkAdvisor.finding(for: drive(link: 5e9, max: 10e9, hubs: [slow])))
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

    func testTheScanCarriesWhatTheDriveAndTheCableSay() throws {
        let bos = bytes("050f160002071002020000000a1003000e00010a0000")
        let disk = RawDisk(bsd: "disk9", mediaName: "Enclosure", size: 1024, ancestors: [
            RawAncestor(cls: "IOUSBHostDevice", name: "Enclosure", props: ["UsbLinkSpeed": NSNumber(value: 480_000_000), UsbCapability.bosKey: bos, "USB Serial Number": "A1"]),
            RawAncestor(cls: "AppleUSB20XHCIARMPort", name: "usb-drd0-port-hs", props: [UsbCapability.cableKey: 10e9]),
            RawAncestor(cls: "AppleARMIODevice", name: "usb-drd0", props: [:])
        ])
        let d = try XCTUnwrap(HardwareScanner.devices(from: [disk], thunderbolt: [:]).first)
        XCTAssertEqual(d.linkBps, 480e6)
        XCTAssertEqual(d.maxLinkBps, 5e9)
        XCTAssertEqual(d.route.first?.cableBps, 10e9)
        XCTAssertEqual(LinkAdvisor.finding(for: d)?.cause, .cableOrPort)

        // A paired Mac sends the same fields, so the finding shows for its drives too.
        let sent = try JSONDecoder().decode(RemoteInventory.self, from: JSONEncoder().encode(RemoteInventory(devices: [d])))
        let shown = try XCTUnwrap(sent.devices(on: "MAC", named: "Studio").first)
        XCTAssertEqual(LinkAdvisor.finding(for: shown)?.title, "Linked at 480 Mb/s, supports 5 Gb/s")
        XCTAssertTrue(LinkAdvisor.finding(for: shown)?.advice.hasPrefix("The cable is rated for 10 Gb/s") == true)
    }
}
