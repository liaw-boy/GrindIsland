import XCTest
@testable import GrindIsland

final class PlayerSourceTests: XCTestCase {
    private func reading(_ playing: Bool, _ title: String = "Demo Song") -> PlayerReading {
        PlayerReading(title: title, artist: "Demo Artist", duration: 200, position: 10, playing: playing,
                      favorited: false, shuffle: nil, repeatMode: nil, artworkURL: nil)
    }

    func testPollsSlowlyOnlyWhenNothingPlaysAndNobodyLooks() {
        func polls(playing: Bool = false, expanded: Bool = false, idleStreak: Int = 0) -> Int {
            (1...8).filter { MusicTracker.shouldPoll(tick: $0, playing: playing, expanded: expanded, idleStreak: idleStreak) }.count
        }
        XCTAssertEqual(polls(playing: true), 4, "closed: once a second")
        XCTAssertEqual(polls(playing: true, expanded: true), 8)
        XCTAssertEqual(polls(expanded: true), 8)
        XCTAssertEqual(polls(), 2, "paused: every 2 s")
        XCTAssertEqual(polls(idleStreak: 1), 8, "a player that just went away is confirmed at full pace")
        XCTAssertEqual(polls(idleStreak: 2), 8)
        XCTAssertEqual(polls(idleStreak: 3), 2)
    }

    func testOnlyOnePollWaitsAndTheNextOneIsNotLost() {
        let gate = PollGate()
        XCTAssertTrue(gate.enqueue())
        XCTAssertFalse(gate.enqueue(), "one is already waiting")
        gate.started()
        XCTAssertTrue(gate.enqueue(), "a request during a running poll gets its own")
    }

    private func line(_ s: String) -> String { s.replacingOccurrences(of: "|||", with: MusicTracker.separator) }

    func testParsesMusicLine() {
        let r = MusicTracker.parseReading(line("Demo Song|||Demo Artist|||245.5|||12.25|||playing|||1|||0|||all"), source: .music)
        XCTAssertEqual(r?.title, "Demo Song")
        XCTAssertEqual(r?.duration, 245.5)
        XCTAssertEqual(r?.position, 12.25)
        XCTAssertEqual(r?.playing, true)
        XCTAssertEqual(r?.favorited, true)
        XCTAssertEqual(r?.shuffle, false)
        XCTAssertEqual(r?.repeatMode, "all")
        XCTAssertNil(r?.artworkURL)
    }

    func testParsesSpotifyLineInMilliseconds() {
        let r = MusicTracker.parseReading(line("Demo Song|||Demo Artist|||245500|||3.5|||paused|||-|||1|||true|||https://i.scdn.co/image/demo"), source: .spotify)
        XCTAssertEqual(r?.duration, 245.5, "Spotify reports the duration in ms")
        XCTAssertEqual(r?.playing, false)
        XCTAssertEqual(r?.favorited, false)
        XCTAssertEqual(r?.shuffle, true)
        XCTAssertEqual(r?.repeatMode, "all", "Spotify's repeat is on/off: on = all")
        XCTAssertEqual(r?.artworkURL, "https://i.scdn.co/image/demo")
    }

    func testDecimalCommaLocales() {
        let r = MusicTracker.parseReading(line("Demo Song|||Demo Artist|||245,5|||12,25|||playing|||0|||0|||off"), source: .music)
        XCTAssertEqual(r?.duration, 245.5)
        XCTAssertEqual(r?.position, 12.25)
        XCTAssertEqual(MusicTracker.number("garbage"), 0)
    }

    /// Titles and lengths come from the file's tags: `Int()` of such a length crashed the app again at every launch.
    func testHostileTagsAreOnlyText() {
        for bad in ["inf", "-inf", "nan", "1e300", "-5", "1000001"] {
            XCTAssertEqual(MusicTracker.number(bad), 0, bad)
            let r = MusicTracker.parseReading(line("x|||y|||\(bad)|||\(bad)|||playing|||0|||0|||off"), source: .music)
            XCTAssertEqual(r?.duration, 0, bad)
            XCTAssertEqual(r?.position, 0, bad)
        }
        XCTAssertEqual(MusicTracker.parseReading(line("x|||y|||1e300|||1|||playing|||-|||0|||true|||"), source: .spotify)?.duration, 0)
        // The old separator is part of the title; the new one inside a title shifts nothing.
        let old = MusicTracker.parseReading("a|||b|||1e300" + line("|||Demo Artist|||200|||10|||playing|||0|||0|||off"), source: .music)
        XCTAssertEqual(old?.duration, 200)
        let new = MusicTracker.parseReading(line("a|||1e300|||1e300|||Demo Artist|||200|||10|||playing|||0|||0|||off"), source: .music)
        XCTAssertEqual(new?.title, "a")
        XCTAssertEqual(new?.duration, 200)
        XCTAssertEqual(new?.position, 10)
        XCTAssertEqual(new?.playing, true)
    }

    func testIdleOrBrokenLinesAreNil() {
        XCTAssertNil(MusicTracker.parseReading("IDLE", source: .music))
        XCTAssertNil(MusicTracker.parseReading("", source: .spotify))
        XCTAssertNil(MusicTracker.parseReading(line("a|||b|||c"), source: .music))
    }

    func testPlayingPlayerWins() {
        XCTAssertEqual(MusicTracker.choose(music: reading(false), spotify: reading(true), current: .music)?.0, .spotify)
        XCTAssertEqual(MusicTracker.choose(music: reading(true), spotify: reading(false), current: .spotify)?.0, .music)
    }

    func testBothPlayingOrBothPausedKeepsTheCurrentSource() {
        XCTAssertEqual(MusicTracker.choose(music: reading(true), spotify: reading(true), current: .spotify)?.0, .spotify)
        XCTAssertEqual(MusicTracker.choose(music: reading(false), spotify: reading(false), current: .music)?.0, .music)
    }

    func testOnlyOnePlayerOpen() {
        XCTAssertEqual(MusicTracker.choose(music: nil, spotify: reading(false), current: .music)?.0, .spotify)
        XCTAssertNil(MusicTracker.choose(music: nil, spotify: nil, current: .music))
    }

    func testSpotifyRepeatIsOnOff() {
        XCTAssertEqual(MusicTracker.nextRepeat("off", source: .spotify), "all")
        XCTAssertEqual(MusicTracker.nextRepeat("all", source: .spotify), "off")
        XCTAssertEqual(MusicTracker.nextRepeat("all", source: .music), "one")
    }

    func testAnotherVersionWithTheSameNameIsANewTrack() {
        let old = TrackInfo(title: "Demo Song", artist: "Demo Artist", duration: 200, isPlaying: true)
        XCTAssertFalse(MusicTracker.isNewTrack(old, reading(true)))
        var live = reading(true)
        live.duration = 262
        XCTAssertTrue(MusicTracker.isNewTrack(old, live), "live version: its own lyrics and cover")
        live.duration = 0
        XCTAssertFalse(MusicTracker.isNewTrack(old, live), "length unknown for a moment")
        XCTAssertTrue(MusicTracker.isNewTrack(old, reading(true, "Other Song")))
        // The other version, first reported without its length, is seen once the length is there.
        let between = MusicTracker.track(from: live, after: old, changed: false)
        XCTAssertEqual(between.duration, 200)
        live.duration = 262
        XCTAssertTrue(MusicTracker.isNewTrack(between, live))
        live.duration = 0
        XCTAssertEqual(MusicTracker.track(from: live, after: old, changed: true).duration, 0, "a new track has its own")
    }

    func testMissingSpotifyCoverDropsThePreviousSongsColour() {
        let t = MusicTracker.shared   // never started: no cover address, as for a local file in Spotify
        t.artworkTint = .red
        t.currentArtwork = NSImage(size: NSSize(width: 1, height: 1))
        t.fetchSpotifyArtwork()
        XCTAssertNil(t.currentArtwork)
        XCTAssertEqual(t.artworkTint, .white)
    }

    func testOnlySpotifyCDNArtworkIsDownloaded() {
        XCTAssertNotNil(MusicTracker.allowedArtworkURL("https://i.scdn.co/image/ab67616d0000b273demo"))
        XCTAssertNotNil(MusicTracker.allowedArtworkURL("https://image-cdn-ak.spotifycdn.com/image/demo"))
        XCTAssertNil(MusicTracker.allowedArtworkURL("http://i.scdn.co/image/demo"), "https only")
        XCTAssertNil(MusicTracker.allowedArtworkURL("https://example.com/i.scdn.co/demo"))
        XCTAssertNil(MusicTracker.allowedArtworkURL("https://scdn.co.example.com/demo"))
        XCTAssertNil(MusicTracker.allowedArtworkURL("file:///etc/hosts"))
        XCTAssertNil(MusicTracker.allowedArtworkURL("missing value"))
    }
}

final class KeepAwakeTests: XCTestCase {
    func testTogglesThePowerAssertion() {
        let k = KeepAwake.shared
        addTeardownBlock { if k.isOn { k.toggle() } }   // never leave the Mac kept awake
        XCTAssertFalse(k.isOn)
        k.toggle()
        XCTAssertTrue(k.isOn, "macOS accepted the no-sleep assertion")
        k.toggle()
        XCTAssertFalse(k.isOn)
    }
}
