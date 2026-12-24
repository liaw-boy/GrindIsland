import SwiftUI
import XCTest
@testable import GrindIsland

/// The lyric loop follows the display while lyrics move and rests otherwise (it used to wake the app all day).
final class LyricSyncTests: XCTestCase {
    private let lyrics = LyricService.shared, music = MusicTracker.shared

    override func tearDown() {
        music.isPlaying = false
        lyrics.clear()
    }

    private func settled(_ what: String, line: UInt = #line, _ condition: () -> Bool) {
        let end = Date().addingTimeInterval(10)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(condition(), what, line: line)
    }

    private func load(_ lrc: String) {
        lyrics.payloadMemo["v1|Demo Song|Demo Artist|200"] = LyricPayload(lrc: lrc, translation: nil)
        lyrics.fetchLyrics(title: "Demo Song", artist: "Demo Artist", duration: 200)
        settled("lyrics") { lyrics.currentLyrics != nil && lyrics.compactLyrics != nil }
    }

    func testLoopRestsWithoutMovingLyrics() throws {
        guard NSScreen.main != nil else { throw XCTSkip("no display") }
        lyrics.clear()
        settled("no lyrics") { lyrics.syncLink?.isPaused == true }
        load("[00:00.00]one\n[00:00.30]two\n[00:50.00]three")
        settled("paused music") { lyrics.syncLink?.isPaused == true }
        music.isPlaying = true
        settled("playing with lyrics") { lyrics.syncLink?.isPaused == false }
        music.isPlaying = false
        settled("paused again") { lyrics.syncLink?.isPaused == true }
    }

    /// The closed island redrew a paused lyric line 30 times a second.
    func testAPausedLineStandsStillButFollowsASeekAndAnotherOffset() throws {
        guard NSScreen.main != nil else { throw XCTSkip("no display") }
        let hadTrack = music.hasTrack, lead = AppSettings.shared.lyricLead
        defer { music.hasTrack = hadTrack; AppSettings.shared.lyricLead = lead; music.anchor(at: 0) }
        AppSettings.shared.lyricLead = 0
        music.hasTrack = true
        load("[00:00.00]one\n[00:04.00]two")
        let host = NSHostingView(rootView: NotchRootView().environmentObject(NotchGeometry.shared))
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 300), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = host
        defer { w.contentView = nil }
        func tickers(_ v: NSView) -> [TickView] { (v as? TickView).map { [$0] } ?? v.subviews.flatMap(tickers) }

        music.isPlaying = true
        settled("the sweep moves") { tickers(host).contains { !$0.paused } }
        music.isPlaying = false
        settled("still") { !tickers(host).isEmpty && tickers(host).allSatisfy(\.paused) }
        let before = lyrics.compactLineProgress
        AppSettings.shared.lyricLead = 1
        settled("the line follows") { lyrics.compactLineProgress > before + 0.1 }
        XCTAssertEqual(lyrics.compactLineProgress, lyrics.liveCompactProgress(forLine: 0), accuracy: 0.001)
        music.anchor(at: 60)
        XCTAssertEqual(lyrics.compactLineIndex, 1, "a seek while paused, at once: a later update of another kind would hide a missing one")
        XCTAssertTrue(tickers(host).allSatisfy(\.paused))
    }

    func testLongTextTurnsPagesWithReduceMotion() {
        func at(_ t: Double) -> CGFloat { FlowingKaraokeView.pagedOffset(elapsed: t, textW: 500, boxW: 228) }   // 200 pt to read in
        XCTAssertEqual(at(0), 14, "from the start")
        XCTAssertEqual(at(1.9), 14, "stands still")
        XCTAssertEqual(at(2.1), 14 - 160, "a page further, with some overlap")
        XCTAssertEqual(at(4.1), 14 - 300, "up to the end of the text")
        XCTAssertEqual(at(6.1), 14, "and again")
        XCTAssertLessThanOrEqual(FlowingKaraokeView.pagedOffset(elapsed: 9, textW: 0, boxW: 0), 14, "not measured yet: no crash")
    }
}
