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

    func testParsesMusicLine() {
        let r = MusicTracker.parseReading("Demo Song|||Demo Artist|||245.5|||12.25|||playing|||1|||0|||all", source: .music)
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
        let r = MusicTracker.parseReading("Demo Song|||Demo Artist|||245500|||3.5|||paused|||-|||1|||true|||https://i.scdn.co/image/demo", source: .spotify)
        XCTAssertEqual(r?.duration, 245.5, "Spotify reports the duration in ms")
        XCTAssertEqual(r?.playing, false)
        XCTAssertEqual(r?.favorited, false)
        XCTAssertEqual(r?.shuffle, true)
        XCTAssertEqual(r?.repeatMode, "all", "Spotify's repeat is on/off: on = all")
        XCTAssertEqual(r?.artworkURL, "https://i.scdn.co/image/demo")
    }

    func testDecimalCommaLocales() {
        let r = MusicTracker.parseReading("Demo Song|||Demo Artist|||245,5|||12,25|||playing", source: .music)
        XCTAssertEqual(r?.duration, 245.5)
        XCTAssertEqual(r?.position, 12.25)
        XCTAssertEqual(MusicTracker.number("garbage"), 0)
    }

    func testIdleOrBrokenLinesAreNil() {
        XCTAssertNil(MusicTracker.parseReading("IDLE", source: .music))
        XCTAssertNil(MusicTracker.parseReading("", source: .spotify))
        XCTAssertNil(MusicTracker.parseReading("a|||b|||c", source: .music))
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
