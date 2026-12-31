import EventKit
import Foundation

/// Changing and deleting one event in the Mac's calendars. Always just the occurrence shown: the other days of a
/// repeating event stay as they are.
enum CalendarEdits {
    /// Names one occurrence: a repeating event has the same identifier on every day.
    static func key(_ e: EKEvent) -> String { e.calendarItemIdentifier + "\(e.startDate.timeIntervalSince1970)" }

    /// Not in read-only calendars (shared, subscribed, birthdays), and not when other people are invited: the calendar
    /// account would write to them about every change.
    static func isEditable(_ e: EKEvent) -> Bool { e.calendar?.allowsContentModifications == true && !e.hasAttendees }

    /// The occurrence as it is now; nil if it was moved or deleted elsewhere, or can no longer be changed.
    static func find(_ key: String, start: Date, end: Date, in store: EKEventStore) -> EKEvent? {
        store.events(matching: store.predicateForEvents(withStart: start, end: max(end, start.addingTimeInterval(60)), calendars: nil))
            .first { Self.key($0) == key && isEditable($0) }
    }

    /// `title` nil keeps the title; the times are only written when they differ.
    static func change(_ e: EKEvent, title: String?, start: Date, end: Date, in store: EKEventStore) throws {
        if let title { e.title = title }
        if start != e.startDate || end != e.endDate { e.startDate = start; e.endDate = end }
        guard e.hasChanges else { return }   // saving without a change can count as a failure
        do { try store.save(e, span: .thisEvent) } catch { e.reset(); throw error }   // reset: unchanged in our copy too
    }

    static func delete(_ e: EKEvent, in store: EKEventStore) throws {
        do { try store.remove(e, span: .thisEvent) } catch { e.reset(); throw error }
    }

    /// Where an event goes that was opened on the day `opened` and is saved with `day` selected. Only what was changed
    /// moves: an untouched time or length (`minutes` nil) stays exact, and an all-day event only changes its day.
    static func span(start: Date, end: Date, allDay: Bool, opened: Date, day: Date, time: Date, minutes: Int?,
                     calendar cal: Calendar = .current) -> (start: Date, end: Date) {
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: opened), to: cal.startOfDay(for: day)).day ?? 0
        func shifted(_ d: Date) -> Date { days == 0 ? d : cal.date(byAdding: .day, value: days, to: d) ?? d }
        var s = shifted(start)
        if allDay { return (s, shifted(end)) }
        let hm = cal.dateComponents([.hour, .minute], from: time)
        if hm != cal.dateComponents([.hour, .minute], from: start) {
            s = cal.date(bySettingHour: hm.hour ?? 0, minute: hm.minute ?? 0, second: 0, of: s) ?? s
        }
        return (s, s.addingTimeInterval(minutes.map { TimeInterval($0 * 60) } ?? end.timeIntervalSince(start)))
    }

    /// The time of day on the next (`by` 1) or previous (-1) quarter of an hour, on the same day.
    static func quarter(_ d: Date, by n: Int, calendar cal: Calendar = .current) -> Date {
        let m = cal.component(.hour, from: d) * 60 + cal.component(.minute, from: d)
        let to = min(max(n > 0 ? (m / 15 + 1) * 15 : (m + 14) / 15 * 15 - 15, 0), 23 * 60 + 45)
        return cal.date(bySettingHour: to / 60, minute: to % 60, second: 0, of: d) ?? d
    }

    /// In whole minutes.
    static func length(_ start: Date, _ end: Date) -> Int { Int(end.timeIntervalSince(start) / 60) }

    /// The lengths to choose from: the usual ones and the event's own.
    static func lengths(with own: Int) -> [Int] { Set([15, 30, 45, 60, 90, 120, own]).sorted() }
}
