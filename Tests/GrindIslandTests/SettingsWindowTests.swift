import SwiftUI
import XCTest
@testable import GrindIsland

final class SettingsWindowTests: XCTestCase {
    private struct Ticking: View {
        let tick: () -> Void
        var body: some View {
            Color.clear.frame(width: 780, height: 600)
                .onReceive(Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()) { _ in tick() }
        }
    }
    private func wait(_ s: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    func testNothingInTheWindowRunsOnceItIsClosed() {
        var ticks = 0
        let w = SettingsWindowController.makeWindow()
        autoreleasepool { SettingsWindowController.put(NSHostingController(rootView: Ticking { ticks += 1 }), in: w) }
        wait(0.5)
        let frame = w.frame
        XCTAssertGreaterThan(ticks, 0, "precondition")
        w.close()
        wait(1.5)
        ticks = 0
        wait(0.5)
        XCTAssertEqual(ticks, 0)
        SettingsWindowController.put(NSHostingController(rootView: Ticking {}), in: w)
        wait(0.3)
        XCTAssertEqual(w.frame, frame, "opens again where it was")
    }
}
