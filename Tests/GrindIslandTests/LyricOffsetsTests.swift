import XCTest
@testable import GrindIsland

final class LyricOffsetsTests: XCTestCase {
    private func store() -> (LyricOffsets, UserDefaults) {
        let name = "LyricOffsetsTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return (LyricOffsets(defaults: d), d)
    }

    func testRememberedPerSongClampedAndRounded() {
        let (o, d) = store()
        XCTAssertEqual(o.set(0.34, title: "Demo Song", artist: "Demo Band"), 0.3, accuracy: 1e-9)
        XCTAssertEqual(o.offset(title: "Demo Song", artist: "Demo Band"), 0.3, accuracy: 1e-9)
        XCTAssertEqual(o.offset(title: "Demo Song", artist: "Other Band"), 0, "another artist's song of the same name")
        XCTAssertEqual(o.set(9, title: "Demo Song", artist: "Demo Band"), 3)
        XCTAssertEqual(LyricOffsets(defaults: d).offset(title: "Demo Song", artist: "Demo Band"), 3, "survives a restart")
    }

    func testZeroForgetsTheSongAndCapHolds() {
        let (o, d) = store()
        o.set(0.5, title: "A", artist: "B")
        o.set(0, title: "A", artist: "B")
        XCTAssertNil((d.dictionary(forKey: "lyricOffsets") ?? [:])[LyricOffsets.key(title: "A", artist: "B")])
        for i in 0..<(LyricOffsets.maxSongs + 5) { o.set(1, title: "T\(i)", artist: "X") }
        XCTAssertEqual(d.dictionary(forKey: "lyricOffsets")?.count, LyricOffsets.maxSongs)
        XCTAssertEqual(o.offset(title: "T\(LyricOffsets.maxSongs + 4)", artist: "X"), 1, "the newest is kept")
        XCTAssertEqual(o.set(1, title: "", artist: "X"), 0, "no track, nothing stored")
    }
}
