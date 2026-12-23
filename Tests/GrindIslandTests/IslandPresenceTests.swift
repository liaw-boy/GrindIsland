import AppKit
import CoreMedia
import XCTest
@testable import GrindIsland

final class IslandPresenceTests: XCTestCase {
    private func active(autoHide: Bool = true, playing: Bool = false, attention: Bool = false, expanded: Bool = false,
                        idle: Bool = false, forced: Bool = false) -> Bool {
        IslandPresence.shouldBeActive(autoHideWhenIdle: autoHide, playing: playing, attention: attention,
                                      forceExpanded: expanded, forcedIdle: idle, forcedActive: forced)
    }

    func testHiddenWhenNothingGoingOn() { XCTAssertFalse(active()) }
    func testShownWhilePlaying() { XCTAssertTrue(active(playing: true)) }
    func testShownWhenSomethingNeedsAttention() { XCTAssertTrue(active(attention: true)) }
    func testAlwaysShownWhenAutoHideOff() { XCTAssertTrue(active(autoHide: false)) }
    func testExpandedFlagKeepsItShown() { XCTAssertTrue(active(expanded: true)) }
    func testForcedIdleHidesEvenWhilePlaying() { XCTAssertFalse(active(playing: true, idle: true)) }
    func testForcedActiveWinsOverForcedIdle() { XCTAssertTrue(active(idle: true, forced: true)) }

    func testCollapsedIslandRanking() {
        typealias V = NotchRootView
        XCTAssertEqual(V.rank(macNotice: true, meeting: true, timerAlone: true, recording: true), 2, "a volume/brightness change answers at once")
        XCTAssertEqual(V.rank(macNotice: false, meeting: true, timerAlone: true), 4)
        XCTAssertEqual(V.rank(macNotice: false, meeting: false, timerAlone: true), 3)
        XCTAssertEqual(V.rank(macNotice: false, meeting: false, timerAlone: false), 0)
    }

    func testIslandStaysOpenWhileTheFormIsFilledIn() {
        XCTAssertNil(NotchPanel.collapseDelay(menuOpen: false, typing: true, pointerEntered: true))
        XCTAssertNil(NotchPanel.collapseDelay(menuOpen: true, typing: false, pointerEntered: true))
        XCTAssertEqual(NotchPanel.collapseDelay(menuOpen: false, typing: false, pointerEntered: true), 0.35)
        XCTAssertEqual(NotchPanel.collapseDelay(menuOpen: false, typing: false, pointerEntered: false), 2.5)
    }
}

final class ScreenRecorderTests: XCTestCase {
    func testRecordingRanksBelowMacNoticesAboveMusic() {
        XCTAssertEqual(NotchRootView.rank(macNotice: false, meeting: true, timerAlone: true, recording: true), 5)
        XCTAssertEqual(ScreenRecorder.elapsed(65), "1:05")
        XCTAssertEqual(ScreenRecorder.elapsed(3723), "1:02:03")
        let name = ScreenRecorder.fileName(at: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(name.hasPrefix("螢幕錄影 ") && name.hasSuffix(".mov") && !name.contains("/"))
    }

    func testTakenNameGetsNumberSuffix() {
        let url = URL(fileURLWithPath: "/tmp/demo/截圖 2026-01-01 10.00.00.png")
        XCTAssertEqual(ScreenRecorder.unused(url) { _ in false }, url)
        let taken: Set = [url.path, "/tmp/demo/截圖 2026-01-01 10.00.00 2.png"]
        XCTAssertEqual(ScreenRecorder.unused(url) { taken.contains($0) }.lastPathComponent, "截圖 2026-01-01 10.00.00 3.png")
    }
}

final class ScreenshotKindTests: XCTestCase {
    func testArguments() {
        XCTAssertEqual(ScreenRecorder.screenshotArguments(.screen, display: 2, file: "/tmp/x.png"), ["-D", "2", "/tmp/x.png"])
        XCTAssertEqual(ScreenRecorder.screenshotArguments(.pick, display: 1, file: "/tmp/x.png"), ["-i", "/tmp/x.png"])
    }
}

final class ScreenCaptureSizeTests: XCTestCase {
    func testEvenPixelSizes() {
        let s = ScreenCapture.pixelSize(points: CGSize(width: 1800, height: 1169), scale: 2)
        XCTAssertEqual(s.width, 3600)
        XCTAssertEqual(s.height, 2338)
        let odd = ScreenCapture.pixelSize(points: CGSize(width: 1001, height: 501), scale: 1)
        XCTAssertEqual(odd.width % 2, 0)
        XCTAssertEqual(odd.height % 2, 0)
    }
}

final class ScreenCaptureStartTests: XCTestCase {
    func testWaitsForSoundToSettle() {
        func t(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }
        XCTAssertFalse(ScreenCapture.readyToStart(frame: t(10.1), audioSince: t(10.0), videoSince: t(10.0)))
        XCTAssertTrue(ScreenCapture.readyToStart(frame: t(10.31), audioSince: t(10.0), videoSince: t(10.0)))
        XCTAssertFalse(ScreenCapture.readyToStart(frame: t(10.5), audioSince: nil, videoSince: t(10.0)), "no sound yet")
        XCTAssertTrue(ScreenCapture.readyToStart(frame: t(11.0), audioSince: nil, videoSince: t(10.0)), "no sound at all: start anyway")
    }

    func testPauseDropsAndShifts() {
        func t(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }
        XCTAssertTrue(ScreenCapture.keep(t(9), pausedAt: t(10), resumedAt: nil), "before the pause")
        XCTAssertFalse(ScreenCapture.keep(t(10.5), pausedAt: t(10), resumedAt: nil), "during the pause")
        XCTAssertFalse(ScreenCapture.keep(t(11), pausedAt: nil, resumedAt: t(12)), "captured in the pause, delivered late")
        XCTAssertTrue(ScreenCapture.keep(t(12.1), pausedAt: nil, resumedAt: t(12)))

        var timing = CMSampleTimingInfo(duration: t(0.1), presentationTimeStamp: t(12.5), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        XCTAssertEqual(CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: true, makeDataReadyCallback: nil, refcon: nil,
                                            formatDescription: nil, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample), noErr)
        let moved = ScreenCapture.shifted(sample!, by: t(2))
        XCTAssertEqual(moved.map { CMTimeGetSeconds($0.presentationTimeStamp) } ?? -1, 10.5, accuracy: 0.001)
    }
}
