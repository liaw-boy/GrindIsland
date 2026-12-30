import SwiftUI
import XCTest
@testable import GrindIsland

final class CalendarEditsTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!; return c   // has summer time
    }()
    private func at(_ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0, _ s: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2030, month: m, day: d, hour: h, minute: min, second: s))!
    }
    private func span(_ start: Date, _ end: Date, allDay: Bool = false, opened: Date, day: Date? = nil, time: Date? = nil, minutes: Int? = nil) -> [Date] {
        let r = CalendarEdits.span(start: start, end: end, allDay: allDay, opened: opened, day: day ?? opened, time: time ?? start,
                                   minutes: minutes, calendar: cal)
        return [r.start, r.end]
    }

    func testOnlyWhatWasChangedMoves() {
        let s = at(1, 5, 14, 10, 30), e = at(1, 5, 15, 0, 45)
        XCTAssertEqual(span(s, e, opened: at(1, 5)), [s, e], "nothing changed: to the second")
        XCTAssertEqual(span(s, e, opened: at(1, 5), minutes: 60), [s, s.addingTimeInterval(3600)])
        XCTAssertEqual(span(at(1, 5, 14), at(1, 5, 15), opened: at(1, 5), time: at(1, 5, 9, 30)), [at(1, 5, 9, 30), at(1, 5, 10, 30)])
        XCTAssertEqual(span(at(1, 5, 14), at(1, 5, 15), opened: at(1, 5), day: at(1, 8)), [at(1, 8, 14), at(1, 8, 15)])
    }

    func testAnEventOverSeveralDaysIsNotPulledToTheDayItWasOpenedFrom() {
        let s = at(1, 5, 22), e = at(1, 7, 8)
        XCTAssertEqual(span(s, e, opened: at(1, 6)), [s, e])
        XCTAssertEqual(span(s, e, opened: at(1, 6), day: at(1, 7)), [at(1, 6, 22), at(1, 8, 8)])
        XCTAssertEqual(span(s, e, opened: at(1, 6), time: at(1, 6, 20)), [at(1, 5, 20), at(1, 7, 6)])
    }

    func testAllDayAndSummerTime() {
        // The clocks change on 10 March 2030: the same time of day, and whole days, not 24 hours later.
        XCTAssertEqual(span(at(3, 9), at(3, 9, 23, 59, 59), allDay: true, opened: at(3, 9), day: at(3, 10), time: at(3, 9, 7), minutes: 15),
                       [at(3, 10), at(3, 10, 23, 59, 59)])
        XCTAssertEqual(span(at(3, 9, 14), at(3, 9, 15), opened: at(3, 9), day: at(3, 11)), [at(3, 11, 14), at(3, 11, 15)])
    }

    func testAnUntouchedLengthIsTheEventsOwnNow() {
        // 14:00–15:00 when the form opened; made longer on another device; only the name was changed here.
        let d = EventDraft()
        d.open(.init(id: "a", title: "Demo", start: at(1, 5, 14), end: at(1, 5, 15), color: .blue, joinURL: nil), on: at(1, 5))
        d.title = " Demo review "
        XCTAssertEqual(d.newTitle, "Demo review"); XCTAssertNil(d.newLength)
        XCTAssertEqual(span(at(1, 5, 14), at(1, 5, 16), opened: at(1, 5), time: d.start, minutes: d.newLength), [at(1, 5, 14), at(1, 5, 16)])
        d.minutes = 90
        XCTAssertEqual(d.newLength, 90)
    }

    func testOnlyANewNameMustNotBeEmpty() {
        let d = EventDraft()
        XCTAssertFalse(d.canSave, "a new event")
        d.open(.init(id: "a", title: "", start: at(1, 5, 14), end: at(1, 5, 15), color: .blue, joinURL: nil), on: at(1, 5))
        XCTAssertTrue(d.canSave); XCTAssertNil(d.newTitle)
        d.title = "  "
        XCTAssertFalse(d.canSave)
    }

    func testALongNameIsNotCutWhenItIsChanged() {
        let d = EventDraft(), long = String(repeating: "a", count: 250)
        d.open(.init(id: "a", title: long, start: at(1, 5, 14), end: at(1, 5, 15), color: .blue, joinURL: nil), on: at(1, 5))
        d.title = "b" + long
        XCTAssertEqual(d.newTitle?.count, 251)
    }

    func testQuarterSteps() {
        func q(_ h: Int, _ m: Int, _ n: Int) -> Date { CalendarEdits.quarter(at(1, 5, h, m), by: n, calendar: cal) }
        XCTAssertEqual([q(14, 0, 1), q(14, 10, 1), q(14, 0, -1), q(14, 10, -1)], [at(1, 5, 14, 15), at(1, 5, 14, 15), at(1, 5, 13, 45), at(1, 5, 14)])
        XCTAssertEqual([q(0, 0, -1), q(0, 5, -1), q(23, 45, 1), q(23, 50, 1)], [at(1, 5), at(1, 5), at(1, 5, 23, 45), at(1, 5, 23, 45)], "stays on the day")
    }

    func testTheEventsOwnLengthCanBeChosen() {
        XCTAssertEqual(CalendarEdits.lengths(with: 30), [15, 30, 45, 60, 90, 120])
        XCTAssertEqual(CalendarEdits.lengths(with: 50), [15, 30, 45, 50, 60, 90, 120])
    }

    func testTheChangesOutliveTheFormButNotAnotherEvent() {
        func item(_ id: String, _ title: String) -> CalendarService.Item {
            .init(id: id, title: title, start: at(1, 5, 14), end: at(1, 5, 14, 50), color: .blue, joinURL: nil, editable: true)
        }
        let d = EventDraft(), a = item("a", "Demo sync")
        d.open(a, on: at(1, 5))
        XCTAssertEqual(d.title, "Demo sync"); XCTAssertEqual(d.minutes, 50); XCTAssertEqual(d.start, a.start)
        d.title = "Demo rev"
        d.open(a, on: at(1, 5))
        XCTAssertEqual(d.title, "Demo rev", "the form went away without 取消")
        d.open(item("a", "Renamed elsewhere"), on: at(1, 5))
        XCTAssertEqual(d.title, "Renamed elsewhere")
        d.open(item("b", "Demo lunch"), on: at(1, 5))
        XCTAssertEqual(d.title, "Demo lunch")
        d.clear()
        XCTAssertNil(d.target)
    }
}
