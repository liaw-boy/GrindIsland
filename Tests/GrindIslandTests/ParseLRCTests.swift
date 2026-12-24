import XCTest
@testable import GrindIsland

final class ParseLRCTests: XCTestCase {
    func testOversizeInputIsCapped() {
        // Many time tags on one line expand into many entries: capped, and fast.
        let tags = (0..<5_000).map { String(format: "[%02d:%02d.00]", $0 / 60 % 60, $0 % 60) }.joined()
        let start = Date()
        let doc = LyricService.parseLRC(lrc: tags + "la", translationLrc: tags + "啦")
        XCTAssertEqual(doc.lines.count, LyricService.maxLRCLines)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        let huge = String(repeating: "[00:01.00]x\n", count: 20_000)   // over maxLRCBytes
        XCTAssertTrue(LyricService.parseLRC(lrc: huge, translationLrc: nil).lines.isEmpty)
        XCTAssertEqual(LyricService.parseLRC(lrc: "[00:01.00]a", translationLrc: huge).lines.map(\.translation), [nil])
    }

    func testOnlyTheFirstLinesOfAHugeFileAreRead() {
        let blank = String(repeating: "\n", count: LyricService.maxFileLines)
        XCTAssertTrue(LyricService.parseLRC(lrc: blank + "[00:01.00]too far down", translationLrc: nil).lines.isEmpty)
        XCTAssertEqual(LyricService.parseLRC(lrc: String(blank.dropLast()) + "[00:01.00]last\n\n", translationLrc: nil).lines.map(\.text), ["last"])
        XCTAssertEqual(LyricService.parseLRC(lrc: String(repeating: "\n", count: 50) + "[offset:500]\n[00:01.00]a", translationLrc: nil).lines.map(\.startTime), [1],
                       "the offset belongs in the head")
    }

    func testAHugeLineIsCut() {
        // Also when it is one single character with very many combining marks.
        for long in [String(repeating: "啦", count: 60_000), "a" + String(repeating: "\u{301}", count: 90_000)] {
            let line = LyricService.parseLRC(lrc: "[00:01.00]" + long, translationLrc: "[00:01.00]" + long).lines.first
            XCTAssertEqual(line?.text.unicodeScalars.count, LyricService.maxLineScalars)
            XCTAssertEqual(line?.translation?.unicodeScalars.count, LyricService.maxLineScalars)
        }
        let dashes = "[00:01.00]" + String(repeating: "-", count: 190_000)
        let start = Date()
        XCTAssertEqual(LyricService.parseLRC(lrc: dashes + "\n[00:02.00]kept\r\n", translationLrc: dashes).lines.map(\.text), ["kept"])
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    func testAByteOrderMarkDoesNotCostTheFirstLine() {
        XCTAssertEqual(LyricService.parseLRC(lrc: "\u{FEFF}[00:01.00]first\n[00:02.00]second", translationLrc: nil).lines.map(\.text), ["first", "second"])
    }

    func testTheFilesOffsetMovesAllLines() {
        func starts(_ head: String, _ translation: String? = nil) -> [Double] {
            LyricService.parseLRC(lrc: head + "\n[00:10.00]a\n[00:20.00]b", translationLrc: translation).lines.map(\.startTime)
        }
        XCTAssertEqual(starts("[offset:+500]"), [9.5, 19.5], "positive: earlier")
        XCTAssertEqual(starts("\u{FEFF}[Offset: -1500]\r"), [11.5, 21.5])
        XCTAssertEqual(starts("[offset:0]"), [10, 20])
        XCTAssertEqual(starts("[offset:99999999]"), [10, 20], "nonsense is ignored")
        // The translation of a file with an offset carries the same times, with or without repeating the tag.
        for t in ["[00:10.00]甲\n[00:20.00]乙", "[offset:2000]\n[00:10.00]甲\n[00:20.00]乙"] {
            XCTAssertEqual(LyricService.parseLRC(lrc: "[offset:2000]\n[00:10.00]a\n[00:20.00]b", translationLrc: t).lines.map(\.translation), ["甲", "乙"])
        }
    }

    func testParsesTimesAndTexts() {
        let doc = LyricService.parseLRC(lrc: "[00:10.50]first line\n[00:15.00]second line", translationLrc: nil)
        XCTAssertEqual(doc.lines.map(\.text), ["first line", "second line"])
        XCTAssertEqual(doc.lines[0].startTime, 10.5, accuracy: 0.001)
        XCTAssertEqual(doc.lines[1].startTime, 15, accuracy: 0.001)
    }

    func testEndTimeIsNextLineStartAndLastGetsFiveSeconds() {
        let doc = LyricService.parseLRC(lrc: "[00:10.00]a\n[00:14.00]b", translationLrc: nil)
        XCTAssertEqual(doc.lines[0].endTime, 14, accuracy: 0.001)
        XCTAssertEqual(doc.lines[1].endTime, 19, accuracy: 0.001)
    }

    func testThreeDigitMillisecondsAreMilliseconds() {
        let doc = LyricService.parseLRC(lrc: "[01:02.345]line", translationLrc: nil)
        XCTAssertEqual(doc.lines[0].startTime, 62.345, accuracy: 0.0001)
    }

    func testIdsAreSequential() {
        let doc = LyricService.parseLRC(lrc: "[00:01.00]a\n[00:02.00]b\n[00:03.00]c", translationLrc: nil)
        XCTAssertEqual(doc.lines.map(\.id), [0, 1, 2])
    }

    func testEmptyTextAndCreditLinesAreDropped() {
        let lrc = "[00:00.00]作词：虚构作者\n[00:00.50]Composer: Someone\n[00:01.00]\n[00:02.00]real line"
        let doc = LyricService.parseLRC(lrc: lrc, translationLrc: nil)
        XCTAssertEqual(doc.lines.map(\.text), ["real line"])
    }

    func testMetadataAndGarbageLinesAreIgnored() {
        let lrc = "[ti:Demo]\n[ar:Nobody]\nnot a lyric\n[00:05.00]kept"
        XCTAssertEqual(LyricService.parseLRC(lrc: lrc, translationLrc: nil).lines.map(\.text), ["kept"])
    }

    func testEmptyInputGivesEmptyDoc() {
        XCTAssertTrue(LyricService.parseLRC(lrc: "", translationLrc: nil).lines.isEmpty)
    }

    func testTranslationMatchesWithinHalfSecond() {
        let doc = LyricService.parseLRC(lrc: "[00:10.00]hello\n[00:20.00]world",
                                        translationLrc: "[00:10.30]你好\n[00:25.00]不相干")
        XCTAssertEqual(doc.lines[0].translation, "你好")
        XCTAssertNil(doc.lines[1].translation)
    }

    func testWindowsLineEndingsStillParse() {
        let doc = LyricService.parseLRC(lrc: "[00:01.00]a\r\n[00:02.00]b\r\n", translationLrc: nil)
        XCTAssertEqual(doc.lines.map(\.text), ["a", "b"])
    }

    func testBilingualFileWithTwoLinesAtOneTime() {
        let doc = LyricService.parseLRC(lrc: "[00:10.00]hello\n[00:10.00]你好\n[00:14.00]bye\n[00:14.00]再見", translationLrc: nil)
        XCTAssertEqual(doc.lines.map(\.text), ["hello", "bye"])
        XCTAssertEqual(doc.lines.map(\.translation), ["你好", "再見"])
        XCTAssertEqual(doc.lines[0].endTime, 14, accuracy: 0.001)
        let duet = LyricService.parseLRC(lrc: "[00:01.00]a\n[00:01.00]b\n[00:02.00]c\n[00:03.00]d", translationLrc: nil)
        XCTAssertEqual(duet.lines.map(\.text), ["a", "b", "c", "d"], "a single shared time is not a translation")
    }
}

final class NoticeInTranslationTests: XCTestCase {
    func testNetEaseNoticeInTheTranslationIsDropped() {
        let lrc = "[03:57.430]見ないフリしていても\n[04:00.096]確かにそこに君の中に\n[04:07.390]-"
        let tr = "[03:57.430]就算你熟视无睹\n[04:00.096]它确实 就在你心里\n[04:07.390](翻译水平有限 授权网易云音乐使用)"
        let doc = LyricService.parseLRC(lrc: lrc, translationLrc: tr)
        XCTAssertEqual(doc.lines.map(\.text), ["見ないフリしていても", "確かにそこに君の中に"])
        XCTAssertEqual(doc.lines.last?.translation, "它确实 就在你心里")
        XCTAssertTrue(LyricService.isPlaceholder("—"))
        XCTAssertFalse(LyricService.isPlaceholder("♪"))
        XCTAssertFalse(LyricService.isPlaceholder("Oh"))
    }

    func testSeveralTagsOnOneLineAndOutOfOrderLines() {
        let doc = LyricService.parseLRC(lrc: "[00:20.00]verse\n[00:10.00][00:30.00]chorus\n[00:05]intro\n[00:25.5]bridge", translationLrc: nil)
        XCTAssertEqual(doc.lines.map(\.text), ["intro", "chorus", "verse", "bridge", "chorus"])
        XCTAssertEqual(doc.lines.map(\.startTime), [5, 10, 20, 25.5, 30])
        XCTAssertEqual(doc.lines[1].endTime, 20, "the end is the next line in time order")
    }

    func testTranslationPicksTheClosestTime() {
        let doc = LyricService.parseLRC(lrc: "[00:10.00]a\n[00:10.40]b",
                                        translationLrc: "[00:10.00][00:20.00]A\n[00:10.40]B")
        XCTAssertEqual(doc.lines.map(\.translation), ["A", "B"])
    }

    func testFullWidthDigitsAreNotATag() {
        XCTAssertNil(LyricService.timeTags("[０１:２３.４５]line"), "no crash, just not a tag")
        XCTAssertEqual(LyricService.timeTags("[1:05.5]x")?.times, [65.5])
    }
}
