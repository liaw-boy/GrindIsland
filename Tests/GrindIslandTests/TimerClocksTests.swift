import XCTest
@testable import GrindIsland

final class TimerClocksTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    func testCountdownEndsOnceAndSaysSoUntilTheNextStart() {
        var c = Countdown()
        c.start(300, at: t0)
        XCTAssertFalse(c.tick(at: at(299)))
        XCTAssertTrue(c.tick(at: at(300)))
        XCTAssertFalse(c.tick(at: at(301)))
        XCTAssertFalse(c.isActive)
        XCTAssertTrue(c.isDone)
        XCTAssertEqual(c.remaining(at: at(400)), 0)
        c.start(c.length, at: at(500))
        XCTAssertFalse(c.isDone)
        XCTAssertEqual(c.remaining(at: at(500)), 300)
    }

    func testCountdownPauseKeepsTheTimeLeft() {
        var c = Countdown()
        c.start(300, at: t0)
        c.pause(at: at(100))
        XCTAssertFalse(c.tick(at: at(9999)))
        XCTAssertEqual(c.remaining(at: at(9999)), 200)
        c.resume(at: at(9999))
        XCTAssertEqual(c.remaining(at: at(9999 + 50)), 150)
        c.stop()
        XCTAssertEqual(c.remaining(at: t0), 300, "back to the chosen length")
    }

    func testCountdownLengthStaysInRangeAndFixedWhileActive() {
        var c = Countdown()
        c.adjust(minutes: -60)
        XCTAssertEqual(c.length, 300, "an hour does not come off five minutes")
        c.adjust(minutes: -4)
        XCTAssertFalse(c.canAdjust(minutes: -1))
        for _ in 0..<30 { c.adjust(minutes: 60) }
        XCTAssertEqual(c.length, 23 * 3600 + 60, "the minutes stay")
        for _ in 0..<99 { c.adjust(minutes: 1) }
        XCTAssertEqual(c.length, 24 * 3600)
        c.start(300, at: t0)
        c.adjust(minutes: 1)
        XCTAssertEqual(c.length, 300)
    }

    func testStopwatchAddsUpAcrossPauses() {
        var s = Stopwatch()
        XCTAssertFalse(s.isActive)
        s.start(at: t0)
        s.pause(at: at(10))
        XCTAssertTrue(s.isActive)
        XCTAssertEqual(s.elapsed(at: at(500)), 10)
        s.start(at: at(500))
        XCTAssertEqual(s.elapsed(at: at(505)), 15)
        s.reset()
        XCTAssertFalse(s.isActive)
        XCTAssertEqual(s.elapsed(at: at(600)), 0)
    }

    func testTheIslandShowsARunningClockBeforeAPausedOne() {
        XCTAssertNil(FocusTimer.pick(running: [], active: []))
        XCTAssertEqual(FocusTimer.pick(running: [.stopwatch, .focus, .countdown], active: TimerKind.allCases), .countdown)
        XCTAssertEqual(FocusTimer.pick(running: [.stopwatch], active: TimerKind.allCases), .stopwatch)
        XCTAssertEqual(FocusTimer.pick(running: [], active: [.stopwatch, .focus]), .focus)
    }

    func testClocksRunSideBySideOnOneTicker() {
        let t = FocusTimer()
        t.startCountdown(300)
        t.startStopwatch()
        t.stopCountdown()
        XCTAssertTrue(t.stopwatch.isRunning)
        XCTAssertNotNil(t.ticker, "the stopwatch still needs it")
        t.pauseStopwatch()
        XCTAssertNil(t.ticker)
    }

    func testTheCountdownEndsByItself() {
        let t = FocusTimer()
        t.startCountdown(0.1)
        XCTAssertEqual(t.shown, .countdown)
        let ended = expectation(description: "ended")
        let sub = t.$countdown.sink { if $0.isDone { ended.fulfill() } }
        wait(for: [ended], timeout: 3)
        sub.cancel()
        XCTAssertNil(t.shown)
        XCTAssertNil(t.ticker)
    }

    func testEachClockKeepsTheIslandUp() {
        let hides = AppSettings.shared.autoHideWhenIdle
        AppSettings.shared.autoHideWhenIdle = true
        defer { AppSettings.shared.autoHideWhenIdle = hides }
        let t = FocusTimer.shared, island = IslandPresence.shared
        func wait(until active: Bool, _ what: String) {
            let end = Date().addingTimeInterval(2)
            while island.isActive != active, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            XCTAssertEqual(island.isActive, active, what)
        }
        defer { t.stopCountdown(); t.resetStopwatch() }
        NoticeCenter.shared.dismiss()
        wait(until: false, "nothing runs")
        t.startCountdown(60)
        wait(until: true, "countdown")
        t.stopCountdown()
        wait(until: false, "countdown stopped")
        t.startStopwatch()
        wait(until: true, "stopwatch")
        t.resetStopwatch()
        wait(until: false, "stopwatch reset")
    }

    func testFaceTimes() {
        let t = FocusTimer()
        t.startCountdown(90 * 60)
        defer { t.stopCountdown() }
        XCTAssertEqual(t.face(.countdown).time, "1:30:00")
        XCTAssertEqual(t.face(.stopwatch).time, "0:00")
        XCTAssertEqual(t.face(.focus).time, "25:00")
    }
}
