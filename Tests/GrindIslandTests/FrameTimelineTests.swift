import AppKit
import XCTest
@testable import GrindIsland

/// Both used to keep the app awake at the display's full rate, all the time music played.
final class FrameTimelineTests: XCTestCase {
    private let system = Motion.isReduced
    override func setUp() { Motion.isReduced = { false } }
    override func tearDown() { Motion.isReduced = system }

    func testTheBarsAreMovedByCoreAnimationAndOnlyWhilePlaying() {
        let v = AudioBarsView()
        v.show(playing: true, tint: .white)
        XCTAssertEqual(v.bars.count, 4)
        XCTAssertTrue(v.bars.allSatisfy { $0.animation(forKey: "wave") != nil })
        v.show(playing: false, tint: .white)
        XCTAssertTrue(v.bars.allSatisfy { $0.animation(forKey: "wave") == nil })
    }

    func testATickerRunsOnlyInAWindowAndRestsWhilePaused() throws {
        guard NSScreen.main != nil else { throw XCTSkip("no display") }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless], backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        let v = TickView()
        v.paused = true
        XCTAssertNil(v.link)
        w.contentView?.addSubview(v)
        XCTAssertEqual(v.link?.isPaused, true)
        v.paused = false
        XCTAssertEqual(v.link?.isPaused, false)
        v.removeFromSuperview()
        XCTAssertNil(v.link)
    }
}
