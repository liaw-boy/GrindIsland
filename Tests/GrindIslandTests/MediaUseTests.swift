import XCTest
@testable import GrindIsland

final class MediaUseTests: XCTestCase {
    func testNotAnnouncedAgainRightAfterItStopped() {
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(MediaUse.shouldAnnounce(lastOff: nil, now: now))
        XCTAssertFalse(MediaUse.shouldAnnounce(lastOff: now.addingTimeInterval(-4), now: now), "a call app toggling the device")
        XCTAssertTrue(MediaUse.shouldAnnounce(lastOff: now.addingTimeInterval(-60), now: now))
    }

    func testNotices() {
        XCTAssertEqual(MediaUse.notice(.mic, app: "Demo Call").detail, "Demo Call")
        XCTAssertEqual(MediaUse.notice(.mic, app: nil).title, "麥克風使用中")
        XCTAssertEqual(MediaUse.notice(.camera, app: nil).icon, "video.fill")
        XCTAssertEqual(MediaUse.notice(.mic, app: String(repeating: "x", count: 99) + "\n").detail.count, 30)
    }

    func testLiveReadsDoNotFail() {
        // Whatever the machine is doing: the reads return without crashing, and an app list implies the microphone is on.
        let mic = MediaUse.anyInputRunning()
        _ = MediaUse.anyCameraRunning()
        if !MediaUse.inputApps().isEmpty { XCTAssertTrue(mic) }
    }
}
