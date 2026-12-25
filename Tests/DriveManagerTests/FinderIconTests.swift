import XCTest
@testable import DriveManager

final class FinderIconTests: XCTestCase {
    private let volume = Volume(id: "disk4s1", name: "Archive", fs: "APFS", size: 4_000_000_000_000, mount: "/Volumes/Archive", disk: "disk4", uuid: "UUID-1")
    private func device(bus: String = "USB", link: Double? = 5e9, connected: Bool = true) -> Device {
        Device(id: "usb:1:2", model: "Expansion HDD", vendor: "Seagate", media: "HDD", bus: bus, linkBps: link, size: 4_000_000_000_000,
               disks: ["disk4"], volumes: [volume], route: [], connected: connected)
    }
    private func everything() -> VolumeIconSettings {
        var s = VolumeIconSettings()
        s.enabled = true; s.measuredSpeed = true; s.health = true
        return s
    }

    func testIconsAreOffUntilTurnedOnAndOldFilesLoadWithTheDefaults() throws {
        XCTAssertFalse(VolumeIconSettings().enabled)
        let saved = try JSONDecoder().decode(VolumeIconSettings.self, from: Data(#"{"enabled":true,"tags":false}"#.utf8))
        XCTAssertTrue(saved.enabled)
        XCTAssertFalse(saved.tags)
        XCTAssertTrue(saved.space)
        XCTAssertTrue(saved.hardware)
        XCTAssertFalse(saved.measuredSpeed)
        XCTAssertEqual(try JSONDecoder().decode(VolumeIconSettings.self, from: JSONEncoder().encode(saved)), saved)
    }

    func testContentShowsWhatIsTurnedOn() {
        let note = Note(nickname: "VAULT", readMBs: 258, tags: ["archive", "backup"])
        let all = FinderIconContent.make(device: device(), note: note, volumeTags: ["backup", "photos"], settings: everything(),
                                         free: 1_200_000_000_000, total: 4_000_000_000_000)
        XCTAssertEqual(all.usedPercent, 70)
        XCTAssertEqual(all.free, "1.2 TB")
        XCTAssertEqual(all.tags, ["archive", "backup", "photos"])
        XCTAssertEqual(all.connection, "USB")
        XCTAssertEqual(all.link, "5 Gb/s")
        XCTAssertEqual(all.measured, "258 MB/s")
        XCTAssertEqual(all.health, .ok)
        XCTAssertTrue(all.hardware)

        var off = VolumeIconSettings()
        off.hardware = false; off.space = false; off.tags = false; off.connection = false; off.linkSpeed = false
        let bare = FinderIconContent.make(device: device(), note: note, volumeTags: ["photos"], settings: off, free: 1, total: 2)
        XCTAssertEqual(bare, FinderIconContent(model: "Expansion HDD", nickname: "VAULT", generic: .hdd, hardware: false))
    }

    func testFastDrivesShowGigabytesAndAnUnknownBusShowsNothing() {
        let content = FinderIconContent.make(device: device(bus: "?", link: nil), note: Note(readMBs: 2347), volumeTags: [], settings: everything(), free: nil, total: nil)
        XCTAssertEqual(content.measured, "2.3 GB/s")
        XCTAssertNil(content.connection)
        XCTAssertNil(content.link)
        XCTAssertNil(content.usedPercent)
    }

    func testAnIconIsRedrawnAtOnceForAnEditButNotForEveryChangeOfFreeSpace() {
        let note = Note(tags: ["archive"])
        func content(free: Int64, tags: [String] = []) -> FinderIconContent {
            FinderIconContent.make(device: device(), note: note, volumeTags: tags, settings: everything(), free: free, total: 4_000_000_000_000)
        }
        let drawn = content(free: 1_200_000_000_000)
        let now = Date()
        XCTAssertTrue(FinderIconRules.due(drawn, drawn: nil, writtenAt: nil, now: now))
        XCTAssertFalse(FinderIconRules.due(drawn, drawn: drawn, writtenAt: now.addingTimeInterval(-86400), now: now))
        // A new tag is an edit: drawn straight away.
        XCTAssertTrue(FinderIconRules.due(content(free: 1_200_000_000_000, tags: ["new"]), drawn: drawn, writtenAt: now.addingTimeInterval(-5), now: now))
        // Free space alone waits for the interval.
        let fuller = content(free: 900_000_000_000)
        XCTAssertFalse(FinderIconRules.due(fuller, drawn: drawn, writtenAt: now.addingTimeInterval(-60), now: now))
        XCTAssertTrue(FinderIconRules.due(fuller, drawn: drawn, writtenAt: now.addingTimeInterval(-FinderIconRules.liveInterval - 1), now: now))
    }

    func testVolumesThatMustNotBeWrittenToAreRefusedWithAReason() {
        func block(_ v: Volume, _ d: Device? = nil, failing: Bool = false, writable: Bool = true) -> String? {
            FinderIconRules.block(volume: v, device: d ?? device(), failing: failing, writable: writable)
        }
        XCTAssertNil(block(volume))
        XCTAssertNotNil(block(volume, device(connected: false)))
        var v = volume; v.mount = nil
        XCTAssertEqual(block(v)?.hasPrefix("Not mounted"), true)
        v = volume; v.mount = "/System/Volumes/Data"
        XCTAssertEqual(block(v)?.contains("startup"), true)
        v = volume; v.roles = ["Backup"]
        XCTAssertEqual(block(v)?.contains("Time Machine"), true)
        v = volume; v.fs = "NTFS"
        XCTAssertEqual(block(v)?.contains("NTFS"), true)
        v = volume; v.fs = "exFAT"
        XCTAssertNil(block(v))
        XCTAssertEqual(block(volume, writable: false)?.hasPrefix("Read-only"), true)
        XCTAssertEqual(block(volume, failing: true)?.contains("failing"), true)
        XCTAssertNotNil(block(volume, device(bus: diskImageBus)))
        // An HFS+ Time Machine destination has no role; it is known by its backup database.
        v = volume; v.fs = "HFS+"
        XCTAssertEqual(FinderIconRules.block(volume: v, device: device(), failing: false, writable: true, timeMachine: true)?.contains("Time Machine"), true)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("finder-icon-tm-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("Backups.backupdb"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertTrue(FinderIconRules.timeMachine(folder.path))
        XCTAssertFalse(FinderIconRules.timeMachine(folder.appendingPathComponent("Backups.backupdb").path))
    }

    func testAPairedMacOnAnOlderVersionSendsNoIconSettings() throws {
        let old = try JSONDecoder().decode(RemoteInventory.self, from: JSONEncoder().encode(RemoteInventory()))
        XCTAssertNil(old.volumeIcons)
        var new = RemoteInventory()
        new.volumeIcons = ["UUID-1": everything()]
        new.iconBlocks = ["UUID-2": "Read-only."]
        let sent = try JSONDecoder().decode(RemoteInventory.self, from: JSONEncoder().encode(new))
        XCTAssertEqual(sent.volumeIcons?["UUID-1"], everything())
        XCTAssertEqual(sent.iconBlocks?["UUID-2"], "Read-only.")
    }
}
