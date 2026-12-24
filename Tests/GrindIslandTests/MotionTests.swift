import AppKit
import SwiftUI
import XCTest
@testable import GrindIsland

final class MotionTests: XCTestCase {
    private let system = Motion.isReduced
    override func tearDown() { Motion.isReduced = system }

    func testReduceMotionLeavesOutTravelZoomAndBounce() {
        Motion.isReduced = { false }
        XCTAssertEqual(Motion.distance(36), 36)
        XCTAssertEqual(Motion.scale(0.8), 0.8)
        XCTAssertEqual(Motion.open, .spring(response: 0.46, dampingFraction: 0.72))
        Motion.isReduced = { true }
        XCTAssertEqual(Motion.distance(36), 0)
        XCTAssertEqual(Motion.scale(0.8), 1)
        for a in [Motion.open, Motion.close, Motion.standard, Motion.fill, Motion.lyric, Motion.swell(damping: 0.8)] { XCTAssertEqual(a, .easeOut(duration: 0.2)) }
    }

    func testTheBarsStandStillWithReduceMotion() {
        Motion.isReduced = { true }
        let v = AudioBarsView()
        v.show(playing: true, tint: .white)
        XCTAssertTrue(v.bars.allSatisfy { $0.animation(forKey: "wave") == nil })
    }
}
