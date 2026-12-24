import XCTest
@testable import GrindIsland

final class IslandControlsTests: XCTestCase {
    func testArrowKeysMoveASliderByItsStepAndStopAtTheEnds() {
        XCTAssertEqual(IslandSlider.nudged(1.0, by: 1, in: 0.6...1.5, step: 0.05), 1.05, accuracy: 1e-9)
        XCTAssertEqual(IslandSlider.nudged(0.6, by: -1, in: 0.6...1.5, step: 0.05), 0.6, accuracy: 1e-9)
        XCTAssertEqual(IslandSlider.nudged(0.5, by: 1, in: 0...1, step: 0), 0.55, accuracy: 1e-9)      // no step: a twentieth
        XCTAssertEqual(IslandSlider.nudged(0.98, by: 1, in: 0...1, step: 0), 1, accuracy: 1e-9)
        XCTAssertEqual(IslandSlider.nudged(0.07, by: 0, in: -1...1, step: 0.05), 0.05, accuracy: 1e-9)  // VoiceOver's own step lands on ours
    }
}
