import XCTest
@testable import GrindIsland

/// The lyric loop follows the display while lyrics move and rests otherwise (it used to wake the app all day).
final class LyricSyncTests: XCTestCase {
    private let lyrics = LyricService.shared, music = MusicTracker.shared

    override func tearDown() {
        music.isPlaying = false
        lyrics.clear()
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }

    func testLoopRestsWithoutMovingLyrics() throws {
        lyrics.clear()
        settle()
        guard let link = lyrics.syncLink else { throw XCTSkip("no display") }
        XCTAssertTrue(link.isPaused, "no lyrics")
        lyrics.payloadMemo["v1|Demo Song|Demo Artist|200"] = LyricPayload(lrc: "[00:00.00]one\n[00:00.30]two\n[00:50.00]three", translation: nil)
        lyrics.fetchLyrics(title: "Demo Song", artist: "Demo Artist", duration: 200)
        settle()
        XCTAssertNotNil(lyrics.currentLyrics)
        XCTAssertTrue(link.isPaused, "paused music")
        music.isPlaying = true
        settle()
        XCTAssertFalse(link.isPaused, "playing with lyrics")
        music.isPlaying = false
        settle()
        XCTAssertTrue(link.isPaused, "paused again")
    }
}
