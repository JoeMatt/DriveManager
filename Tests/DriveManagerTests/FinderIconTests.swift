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
        // The startup volume, which the scanner lists by its Data volume, waits for its one-time
        // administrator step, and says which.
        v = volume; v.mount = "/"
        XCTAssertEqual(block(v)?.contains("--startup-icon-setup"), true)
        v = volume; v.mount = "/System/Volumes/Data"; v.roles = ["Data"]
        XCTAssertEqual(block(v)?.contains("--startup-icon-setup"), true)
        XCTAssertNil(FinderIconRules.block(volume: v, device: device(), failing: false, writable: false, startupReady: true))
        XCTAssertEqual(FinderIconRules.block(volume: v, device: device(), failing: true, writable: false, startupReady: true)?.contains("failing"), true)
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

    func testStyleAndColourAreKeptAndSettingsFromBeforeThemStillLoad() throws {
        var settings = VolumeIconSettings()
        settings.enabled = true; settings.style = .ring; settings.accent = .purple
        let back = try JSONDecoder().decode(VolumeIconSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(back, settings)
        let old = try JSONDecoder().decode(VolumeIconSettings.self, from: Data(#"{"enabled":true,"space":true}"#.utf8))
        XCTAssertEqual(old.style, .card)
        XCTAssertEqual(old.accent, .auto)
        // A style from a newer version falls back to the standard one instead of losing the settings.
        let newer = try JSONDecoder().decode(VolumeIconSettings.self, from: Data(#"{"enabled":true,"style":"hologram","accent":"teal"}"#.utf8))
        XCTAssertTrue(newer.enabled)
        XCTAssertEqual(newer.style, .card)
        XCTAssertEqual(newer.accent, .auto)
    }

    func testAnIconFileForTheStartupVolumeHoldsEverySize() throws {
        let image = NSImage(size: NSSize(width: 1024, height: 1024))
        for pixels in [16, 32, 64, 128, 256, 512, 1024] {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                                        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            image.addRepresentation(bitmap)
        }
        let data = try XCTUnwrap(FinderIconStartup.icns(image))
        XCTAssertEqual(String(decoding: data.prefix(4), as: UTF8.self), "icns")
        XCTAssertEqual(data[4..<8].reduce(0) { $0 << 8 | Int($1) }, data.count)
        // Walk the entries: each is a four-letter kind, its length, and a PNG.
        var kinds: [String] = [], offset = 8
        while offset + 8 <= data.count {
            kinds.append(String(decoding: data[offset..<offset + 4], as: UTF8.self))
            let length = data[offset + 4..<offset + 8].reduce(0) { $0 << 8 | Int($1) }
            XCTAssertEqual(Array(data[offset + 8..<offset + 12]), [0x89, 0x50, 0x4E, 0x47])
            offset += length
        }
        XCTAssertEqual(offset, data.count)
        XCTAssertEqual(kinds, ["ic11", "ic12", "ic07", "ic08", "ic13", "ic09", "ic14", "ic10"])
        // A whole file is someone's icon; one cut short is a write that failed.
        XCTAssertFalse(FinderIconStartup.damaged(data))
        XCTAssertTrue(FinderIconStartup.damaged(data.prefix(data.count / 2)))
        XCTAssertTrue(FinderIconStartup.damaged(Data()))
        // An image missing a size makes no file rather than a partial one.
        XCTAssertNil(FinderIconStartup.icns(NSImage(size: NSSize(width: 16, height: 16))))
    }

    func testChoosingThePhotoAlreadyInPlaceOrAnUnusableFileKeepsThePhoto() throws {
        let model = "Test Drive \(UUID().uuidString)"
        defer { Artwork.setCustomPhoto(nil, model: model, nickname: "") }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                                                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try png.write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }

        XCTAssertNil(Artwork.customPhoto(model: model, nickname: ""))
        XCTAssertTrue(Artwork.setCustomPhoto(source, model: model, nickname: ""))
        let placed = try XCTUnwrap(Artwork.customPhoto(model: model, nickname: ""))
        XCTAssertNotNil(Artwork.stamp(model: model, nickname: ""))
        // Choosing the file that is already the drive's photo must not delete it.
        XCTAssertTrue(Artwork.setCustomPhoto(placed, model: model, nickname: ""))
        XCTAssertEqual(try Data(contentsOf: placed), png)
        // Nor does a file that is not a picture.
        let junk = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try Data("not a picture".utf8).write(to: junk)
        defer { try? FileManager.default.removeItem(at: junk) }
        XCTAssertFalse(Artwork.setCustomPhoto(junk, model: model, nickname: ""))
        XCTAssertEqual(try Data(contentsOf: placed), png)
        XCTAssertTrue(Artwork.setCustomPhoto(nil, model: model, nickname: ""))
        XCTAssertNil(Artwork.customPhoto(model: model, nickname: ""))
    }
}
