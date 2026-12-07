import XCTest
@testable import DriveManager

final class TagTests: XCTestCase {
    func testTypedTagsAreTrimmedLowercasedAndSplitOnCommas() {
        XCTAssertEqual(parseTags(" Music, #Backup ,, games "), ["music", "backup", "games"])
    }

    func testAddingKeepsOrderAndDropsRepeats() {
        XCTAssertEqual(addingTags("Backup, music, new", to: ["music", "games"]), ["music", "games", "backup", "new"])
        XCTAssertEqual(addingTags("  ", to: ["music"]), ["music"])
    }

    func testSuggestionsPreferPrefixMatchesAndSkipTagsAlreadySet() {
        let known = ["archive", "backup", "music", "music-go", "old-music", "games"]
        XCTAssertEqual(tagSuggestions(for: "mu", known: known, excluding: ["music"]), ["music-go", "old-music"])
        XCTAssertEqual(tagSuggestions(for: "", known: known, excluding: ["music"], limit: 2), ["archive", "backup"])
    }
}
