import AppKit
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

    func testCountdownKeepsItsNameUntilTheLengthChanges() {
        var c = Countdown()
        c.start(180, name: "Demo tea", at: t0)
        XCTAssertTrue(c.tick(at: at(180)))
        XCTAssertEqual(c.name, "Demo tea", "the notice and the next start still need it")
        c.adjust(minutes: 1)
        XCTAssertEqual(c.name, "")
        c.start(180, name: "Demo tea", at: t0)
        c.start(300, at: t0)
        XCTAssertEqual(c.name, "", "a plain start is not the named one")
    }

    private func savedStore() -> (SavedCountdowns, UserDefaults) {
        let name = "SavedCountdownsTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return (SavedCountdowns(defaults: d), d)
    }

    func testSavedCountdownsSurviveARestart() {
        let (s, d) = savedStore()
        XCTAssertTrue(s.save(name: "  Demo\ntea ", length: 180))
        XCTAssertTrue(s.save(name: "Demo laundry", length: 45 * 60))
        XCTAssertTrue(s.save(name: "Demo tea", length: 240), "the same name changes its length")
        XCTAssertEqual(s.items, [.init(name: "Demo tea", minutes: 4), .init(name: "Demo laundry", minutes: 45)])
        XCTAssertEqual(SavedCountdowns(defaults: d).items, s.items)
        s.remove(s.items[0])
        XCTAssertEqual(SavedCountdowns(defaults: d).items.map(\.name), ["Demo laundry"])
        s.clear()
        XCTAssertTrue(SavedCountdowns(defaults: d).items.isEmpty)
    }

    func testSavedCountdownsRefuseWhatCannotRun() {
        let (s, d) = savedStore()
        XCTAssertFalse(s.save(name: " \n ", length: 180))
        XCTAssertFalse(s.save(name: "Demo", length: 59))
        XCTAssertFalse(s.save(name: "Demo", length: 25 * 3600))
        XCTAssertTrue(s.save(name: String(repeating: "a", count: 99), length: 60))
        XCTAssertEqual(s.items[0].name.count, SavedCountdowns.maxName)
        for i in 0..<99 { s.save(name: "Demo \(i)", length: 60) }
        XCTAssertEqual(s.items.count, SavedCountdowns.maxItems)
        XCTAssertTrue(s.save(name: "Demo 0", length: 120), "a full list can still be changed")

        // Broken entries in the stored list are dropped, the others stay.
        d.set([["name": "Demo", "minutes": 3], ["name": "Demo", "minutes": 5], ["name": "", "minutes": 3], ["name": "Huge", "minutes": Int.max],
               ["name": "Zero", "minutes": 0], ["name": "Text", "minutes": "x"], "junk"] as [Any], forKey: SavedCountdowns.storeKey)
        XCTAssertEqual(SavedCountdowns(defaults: d).items, [.init(name: "Demo", minutes: 3)])
    }

    func testSavedNameCutAtASpaceStillReplacesItselfAfterARestart() {
        let (s, d) = savedStore()
        let long = String(repeating: "a", count: SavedCountdowns.maxName - 1) + " and more"
        XCTAssertTrue(s.save(name: long, length: 60))
        let again = SavedCountdowns(defaults: d)
        XCTAssertTrue(again.save(name: long, length: 120))
        XCTAssertEqual(again.items.map(\.minutes), [2])
    }

    func testACountdownIsASavedOneUntilThatIsRemoved() {
        let (s, _) = savedStore()
        var c = Countdown()
        c.adjust(minutes: 1)
        XCTAssertFalse(s.contains(c))
        s.save(name: "Demo", length: c.length)
        c.rename("Demo")
        XCTAssertTrue(s.contains(c))
        s.save(name: "Demo", length: 60)
        XCTAssertFalse(s.contains(c), "the saved one has another length now")
        s.save(name: "Demo", length: c.length)
        s.clear()
        XCTAssertFalse(s.contains(c))
    }

    /// Scrolling a row that has more than fits must not also turn the page.
    @MainActor func testOnlyARowWithMoreThanFitsScrollsSideways() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let row = NSScrollView(frame: NSRect(x: 100, y: 0, width: 100, height: 20))
        row.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 250, height: 20))
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        box.addSubview(row)
        window.contentView!.addSubview(box)
        let on = NSPoint(x: 150, y: 10), off = NSPoint(x: 50, y: 10)
        XCTAssertTrue(NotchPanel.scrollsSideways(window.contentView!, at: on))
        XCTAssertFalse(NotchPanel.scrollsSideways(window.contentView!, at: off))
        row.documentView!.setFrameSize(NSSize(width: 100, height: 400))
        XCTAssertFalse(NotchPanel.scrollsSideways(window.contentView!, at: on), "only up and down")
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
