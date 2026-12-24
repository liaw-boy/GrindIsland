import EventKit
import XCTest
import SwiftUI
@testable import GrindIsland

final class CalendarServiceTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 2_000_000)

    private func item(startIn m: Double, length: Double = 30) -> CalendarService.Item {
        let s = now.addingTimeInterval(m * 60)
        return .init(id: "e\(m)", title: "Demo sync", start: s, end: s.addingTimeInterval(length * 60), color: .blue, joinURL: nil)
    }

    func testUpcomingWindow() {
        XCTAssertNil(CalendarService.upcoming(in: [item(startIn: 30)], now: now))
        XCTAssertEqual(CalendarService.upcoming(in: [item(startIn: 8)], now: now)?.id, "e8.0")
        XCTAssertEqual(CalendarService.upcoming(in: [item(startIn: -3)], now: now)?.id, "e-3.0", "just started")
        XCTAssertNil(CalendarService.upcoming(in: [item(startIn: -20, length: 60)], now: now), "long past its start")
    }

    func testCountdown() {
        XCTAssertEqual(CalendarService.countdown(to: now.addingTimeInterval(7.5 * 60), now: now), "8 分鐘後")
        XCTAssertEqual(CalendarService.countdown(to: now.addingTimeInterval(59 * 60), now: now), "59 分鐘後")
        XCTAssertEqual(CalendarService.countdown(to: now.addingTimeInterval(151 * 60), now: now), "2 小時 31 分後")
        XCTAssertEqual(CalendarService.countdown(to: now.addingTimeInterval(-10), now: now), "進行中")
    }

    func testMeetingLinkIsHttpsAndKnownHostOnly() {
        XCTAssertEqual(CalendarService.meetingLink(url: nil, location: nil, notes: "Join: https://meet.google.com/abc-defg-hij")?.host, "meet.google.com")
        XCTAssertNil(CalendarService.meetingLink(url: nil, location: "http://zoom.us/j/1", notes: nil), "not https")
        XCTAssertNil(CalendarService.meetingLink(url: nil, location: nil, notes: "see https://example.com/doc"), "not a meeting host")
        XCTAssertNil(CalendarService.meetingLink(url: URL(string: "file:///etc/hosts"), location: nil, notes: nil))
        XCTAssertNil(CalendarService.meetingLink(url: nil, location: nil, notes: "https://evilzoom.us.example.com/x"))
        XCTAssertNil(CalendarService.meetingLink(url: nil, location: nil, notes: "https://evilzoom.us/j/1"), "suffix without a dot")
        XCTAssertNil(CalendarService.meetingLink(url: URL(string: "https://example.com/x"), location: nil, notes: nil), "event URL must be a meeting host too")
        XCTAssertEqual(CalendarService.meetingLink(url: URL(string: "https://us02web.zoom.us/j/1"), location: nil, notes: nil)?.host, "us02web.zoom.us")
    }

    func testDeclinedOrCancelledMeetingsAreNotAnnounced() {
        XCTAssertTrue(CalendarService.attending(status: .none, mine: nil), "an event of one's own")
        XCTAssertTrue(CalendarService.attending(status: .confirmed, mine: .pending))
        XCTAssertFalse(CalendarService.attending(status: .confirmed, mine: .declined))
        XCTAssertFalse(CalendarService.attending(status: .canceled, mine: .accepted))
    }

    func testNewEventDefaultStartStaysOnTheDay() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        func at(_ d: Int, _ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2030, month: 1, day: d, hour: h, minute: m))! }
        func start(_ now: Date, on day: Date) -> Date { CalendarService.defaultStart(on: day, now: now, calendar: cal) }
        XCTAssertEqual(start(at(5, 14, 10), on: at(5, 0, 0)), at(5, 14, 30))
        XCTAssertEqual(start(at(5, 23, 30), on: at(5, 0, 0)), at(5, 23, 30))
        XCTAssertEqual(start(at(5, 23, 31), on: at(5, 0, 0)), at(5, 23, 31), "not 00:00, which the form would save as this morning")
        XCTAssertEqual(start(at(5, 23, 59), on: at(5, 0, 0)), at(5, 23, 59))
        XCTAssertEqual(start(at(5, 23, 45), on: at(8, 0, 0)), at(8, 9, 0), "another day")
    }
}

final class EventDraftTests: XCTestCase {
    func testTheDraftOutlivesTheFormUntilSavedOrCancelled() {
        let d = EventDraft(), first = Date(timeIntervalSince1970: 1_000), later = Date(timeIntervalSince1970: 9_000)
        d.open(suggesting: first)
        XCTAssertEqual(d.start, first)
        d.title = "Demo sync"
        d.minutes = 120
        d.open(suggesting: later)   // the form went away without 取消, and is opened again
        XCTAssertEqual(d.title, "Demo sync")
        XCTAssertEqual(d.start, first, "the chosen time too")
        XCTAssertEqual(d.minutes, 120)
        d.clear()
        d.open(suggesting: later)
        XCTAssertEqual(d.title, "")
        XCTAssertEqual(d.start, later)
        XCTAssertEqual(d.minutes, 30, "a new event starts with the usual length")
    }
}

final class CalendarTitleTests: XCTestCase {
    func testCleanTitle() {
        XCTAssertEqual(CalendarService.cleanTitle("  Demo\nsync  "), "Demo sync")
        XCTAssertEqual(CalendarService.cleanTitle(String(repeating: "a", count: 500)).count, 200)
        XCTAssertTrue(CalendarService.cleanTitle(" \n ").isEmpty)
    }

    func testMonthCells() {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; c.firstWeekday = 1
        let oct = c.date(from: DateComponents(year: 2026, month: 10, day: 1))!   // a Thursday
        let cells = CalendarService.monthCells(oct, calendar: c)
        XCTAssertEqual(cells.prefix(4), [nil, nil, nil, nil])
        XCTAssertEqual(cells[4], 1)
        XCTAssertEqual(cells.last, 31)
        c.firstWeekday = 2   // weeks start on Monday
        XCTAssertEqual(CalendarService.monthCells(oct, calendar: c).prefix(4), [nil, nil, nil, 1])
    }

    func testReminderDueDay() {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Taipei")!
        let day11 = c.date(from: DateComponents(year: 2026, month: 11, day: 11))!
        let allDay12 = c.date(from: DateComponents(year: 2026, month: 11, day: 12))!
        let noon11 = c.date(from: DateComponents(year: 2026, month: 11, day: 11, hour: 12))!
        XCTAssertFalse(CalendarService.isDue(allDay12, on: day11, isToday: false, calendar: c), "next day's all-day reminder")
        XCTAssertTrue(CalendarService.isDue(allDay12, on: allDay12, isToday: false, calendar: c))
        XCTAssertTrue(CalendarService.isDue(noon11, on: day11, isToday: false, calendar: c))
        XCTAssertTrue(CalendarService.isDue(noon11, on: allDay12, isToday: true, calendar: c), "overdue shows today")
        XCTAssertFalse(CalendarService.isDue(noon11, on: allDay12, isToday: false, calendar: c))
    }

    func testRepeatingReminderProjection() {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Taipei")!; c.firstWeekday = 1
        func d(_ m: Int, _ day: Int, _ y: Int = 2026) -> Date { c.date(from: DateComponents(year: y, month: m, day: day))! }
        typealias R = CalendarService.Repeat
        let monthly = R(unit: .month)
        XCTAssertTrue(CalendarService.occurs(on: d(12, 12), first: d(11, 12), rule: monthly, calendar: c))
        XCTAssertTrue(CalendarService.occurs(on: d(1, 12, 2027), first: d(11, 12), rule: monthly, calendar: c))
        XCTAssertFalse(CalendarService.occurs(on: d(12, 11), first: d(11, 12), rule: monthly, calendar: c))
        XCTAssertFalse(CalendarService.occurs(on: d(11, 12), first: d(11, 12), rule: monthly, calendar: c), "its own day is the real one")
        XCTAssertFalse(CalendarService.occurs(on: d(12, 12), first: d(11, 12), rule: R(unit: .month, interval: 2), calendar: c))
        XCTAssertTrue(CalendarService.occurs(on: d(11, 30), first: d(10, 31), rule: R(unit: .month, monthDays: [-1]), calendar: c), "last day")
        XCTAssertFalse(CalendarService.occurs(on: d(1, 12, 2027), first: d(11, 12), rule: R(unit: .month, end: d(12, 31)), calendar: c), "ended")
        // Weekly on Mon + Thu (Nov 2 2026 is a Monday), every other week.
        let biweekly = R(unit: .week, interval: 2, weekdays: [2, 5])
        XCTAssertTrue(CalendarService.occurs(on: d(11, 5), first: d(11, 2), rule: biweekly, calendar: c))
        XCTAssertFalse(CalendarService.occurs(on: d(11, 9), first: d(11, 2), rule: biweekly, calendar: c))
        XCTAssertTrue(CalendarService.occurs(on: d(11, 16), first: d(11, 2), rule: biweekly, calendar: c))
        XCTAssertTrue(CalendarService.occurs(on: d(11, 5), first: d(11, 2), rule: R(unit: .day, interval: 3), calendar: c))
        // Every 2 weeks on Sunday + Monday, weeks starting Monday (rule) while the user's weeks start Sunday.
        let monWeeks = R(unit: .week, interval: 2, weekdays: [1, 2], weekStart: 2)
        XCTAssertTrue(CalendarService.occurs(on: d(11, 8), first: d(11, 2), rule: monWeeks, calendar: c), "Sun 11/8 is in the rule's first week")
        XCTAssertFalse(CalendarService.occurs(on: d(11, 15), first: d(11, 2), rule: monWeeks, calendar: c))
        XCTAssertTrue(CalendarService.occurs(on: d(11, 12, 2027), first: d(11, 12), rule: R(unit: .year), calendar: c))
    }

    func testRepeatingReminderSetPositionsAndCount() {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Taipei")!; c.firstWeekday = 1
        func d(_ m: Int, _ day: Int, _ y: Int = 2026) -> Date { c.date(from: DateComponents(year: y, month: m, day: day))! }
        typealias R = CalendarService.Repeat
        func on(_ day: Date, _ first: Date, _ r: R) -> Bool { CalendarService.occurs(on: day, first: first, rule: r, calendar: c) }
        // 2nd Tuesday of each month (Dec 8 2026, Jan 12 2027).
        let secondTue = R(unit: .month, nthWeekdays: [.init(weekday: 3, n: 2)])
        XCTAssertTrue(on(d(12, 8), d(11, 10), secondTue))
        XCTAssertFalse(on(d(12, 1), d(11, 10), secondTue), "1st Tuesday")
        XCTAssertFalse(on(d(12, 15), d(11, 10), secondTue), "3rd Tuesday")
        XCTAssertTrue(on(d(1, 12, 2027), d(11, 10), secondTue))
        // Last Friday (Dec 25 2026), written either way EventKit stores it.
        XCTAssertTrue(on(d(12, 25), d(11, 27), R(unit: .month, nthWeekdays: [.init(weekday: 6, n: -1)])))
        XCTAssertFalse(on(d(12, 18), d(11, 27), R(unit: .month, nthWeekdays: [.init(weekday: 6, n: -1)])))
        XCTAssertTrue(on(d(12, 25), d(11, 27), R(unit: .month, weekdays: [6], setPositions: [-1])))
        // Last weekday of the month: the set is Mon–Fri, position -1 (Jan 29 2027 is a Friday, Jan 31 a Sunday).
        let lastWorkday = R(unit: .month, weekdays: [2, 3, 4, 5, 6], setPositions: [-1])
        XCTAssertTrue(on(d(1, 29, 2027), d(11, 30), lastWorkday))
        XCTAssertFalse(on(d(1, 28, 2027), d(11, 30), lastWorkday))
        XCTAssertTrue(on(d(12, 31), d(11, 30), lastWorkday), "Thu Dec 31")
        // Every month on every Monday (no position): all Mondays.
        XCTAssertTrue(on(d(12, 14), d(11, 2), R(unit: .month, weekdays: [2])))
        // Yearly: 4th Thursday of November.
        let thanksgiving = R(unit: .year, nthWeekdays: [.init(weekday: 5, n: 4)], months: [11])
        XCTAssertTrue(on(d(11, 25, 2027), d(11, 26), thanksgiving))
        XCTAssertFalse(on(d(11, 26, 2027), d(11, 26), thanksgiving))
        // Ends after 3 times: the first due day is #1, so daily from 11/10 shows 11/11 and 11/12 only.
        let thrice = R(unit: .day, count: 3)
        XCTAssertTrue(on(d(11, 12), d(11, 10), thrice))
        XCTAssertFalse(on(d(11, 13), d(11, 10), thrice))
        // Weekly Mon+Thu, 4 times from Mon 11/2: 11/2, 11/5, 11/9, 11/12.
        let fourTimes = R(unit: .week, weekdays: [2, 5], count: 4)
        XCTAssertTrue(on(d(11, 12), d(11, 2), fourTimes))
        XCTAssertFalse(on(d(11, 16), d(11, 2), fourTimes))
    }
}

final class CalendarMonthDotsTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private func d(_ m: Int, _ day: Int, _ h: Int = 0) -> Date { cal.date(from: DateComponents(year: 2030, month: m, day: day, hour: h))! }

    func testMultiDayEventsMarkEveryDayInTheMonth() {
        let month = d(12, 1), end = d(12, 32)
        let days = CalendarService.daysCovered([
            (d(11, 30, 9), d(12, 3, 18)),   // trip from last month
            (d(12, 10), d(12, 12)),         // all-day, two days (ends at 00:00 of the 12th)
            (d(12, 20, 10), d(12, 20, 11)), // one hour
            (d(12, 25, 8), d(12, 25, 8)),   // zero length
            (d(12, 31, 22), d(1, 2, 10)),   // runs into next month
            (d(11, 1), d(12, 1)),           // ended exactly as the month began
        ], month: month, end: end, calendar: cal)
        XCTAssertEqual(days, [1, 2, 3, 10, 11, 20, 25, 31])
    }
}
