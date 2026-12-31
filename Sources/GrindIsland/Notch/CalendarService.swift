import AppKit
import Combine
import EventKit
import SwiftUI

/// Today's upcoming events from the Mac's calendars, and adding, changing and deleting them. Access is only
/// requested when the user asks for it on the calendar page, never at launch.
final class CalendarService: ObservableObject {
    static let shared = CalendarService()

    struct Item: Identifiable, Equatable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let color: Color
        /// A meeting link (https only) found in the event's URL, location or notes.
        let joinURL: URL?
        var allDay = false
        var editable = false
        var repeats = false
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var authorized = false
    @Published private(set) var now = Date()
    /// The calendar page: the day whose events are listed.
    @Published var selectedDay = Calendar.current.startOfDay(for: Date()) { didSet { loadPage() } }
    @Published private(set) var dayItems: [Item] = []
    /// The month shown in the mini calendar (its first day) and which of its days have events.
    @Published var shownMonth = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date() { didSet { loadMonth() } }
    @Published private(set) var busyDays = Set<Int>()
    /// Reminders (the Reminders app) due on the selected day; today also lists overdue ones. Separate permission.
    struct Todo: Identifiable, Equatable {
        let id: String; let title: String; let due: Date?; let color: Color; let hasTime: Bool
        /// A later occurrence of a repeating reminder (Reminders only stores the next one): shown, not completable here.
        var projected = false
    }

    /// The parts of a repeat rule we project ourselves.
    struct Repeat: Equatable {
        enum Unit { case day, week, month, year }
        struct Nth: Equatable { var weekday: Int; var n: Int }   // "2nd Tuesday" = (3, 2); n < 0 counts from the end
        var unit: Unit
        var interval = 1
        var weekdays: [Int] = []     // Calendar weekday numbers (1 = Sunday)
        var nthWeekdays: [Nth] = []
        var monthDays: [Int] = []    // 1…31, -1 = last day
        var setPositions: [Int] = [] // pick these from the month's matching days ("last weekday" = Mon–Fri, -1)
        var months: [Int] = []       // yearly: which months (empty = the first due's month)
        var end: Date?
        var count: Int?              // ends after this many times (the first due counts as one)
        var weekStart = 0             // the rule's own first weekday (0 = the user's)
    }
    @Published private(set) var dayTodos: [Todo] = []
    @Published private(set) var remindersAuthorized = EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
    var reminderStatus: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .reminder) }

    private let store = EKEventStore()
    private var timer: Timer?
    private var announced = Set<String>()
    private var today = Calendar.current.startOfDay(for: Date())

    /// A meeting is "coming up" in the collapsed island from this many seconds before it starts.
    static let leadSeconds: TimeInterval = 10 * 60
    /// …and stays until this long after it started.
    static let graceSeconds: TimeInterval = 5 * 60

    var status: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }

    func start() {
        authorized = status == .fullAccess
        remindersAuthorized = reminderStatus == .fullAccess
        guard authorized || remindersAuthorized, timer == nil else { return }
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in self?.reload() }
        reload()
        // The timer only keeps the countdown and meeting alerts current; the page and month reload on store changes,
        // when the page opens, and when the day or month changes (their didSet).
        timer = Timer.commonModeTimer(interval: 30, repeats: true) { [weak self] _ in self?.refreshUpcoming() }
    }

    func requestReminderAccess() {
        store.requestFullAccessToReminders { [weak self] granted, _ in
            DispatchQueue.main.async { self?.remindersAuthorized = granted; if granted { self?.start(); self?.loadTodos() } }
        }
    }

    /// A save the Calendar store refused (a read-only calendar, an account offline): say so instead of doing nothing.
    private static func cannotSave() {
        NoticeCenter.shared.post(IslandNotice(icon: "exclamationmark.triangle.fill", tint: .orange, title: String(localized: "無法儲存"),
                                              detail: String(localized: "行事曆或提醒事項拒絕了這項變更"), trailing: "!"), seconds: 4)
    }

    /// Marks a reminder done in the Reminders app.
    func complete(_ t: Todo) {
        guard remindersAuthorized, let r = store.calendarItem(withIdentifier: t.id) as? EKReminder else { return }
        r.isCompleted = true
        do { try store.save(r, commit: true) } catch { r.reset(); Self.cannotSave(); return }   // reset: still open in our copy too
        dayTodos.removeAll { $0.id == t.id }
    }

    private func loadTodos() {
        guard remindersAuthorized else { dayTodos = []; return }
        let cal = Calendar.current
        let day = selectedDay
        let dayEnd = cal.date(byAdding: .day, value: 1, to: day) ?? day
        let isToday = cal.isDateInToday(day)   // today: overdue ones too
        // Everything open up to the end of the day: also the repeating ones whose next due is earlier.
        store.fetchReminders(matching: store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: dayEnd, calendars: nil)) { [weak self] found in
            let todos = (found ?? []).compactMap { r -> Todo? in
                let comps = r.dueDateComponents
                guard let due = comps.flatMap({ cal.date(from: $0) }) else { return nil }
                let base = Todo(id: r.calendarItemIdentifier, title: r.title ?? String(localized: "（無標題）"), due: due,
                                color: Color(nsColor: r.calendar?.color ?? .systemOrange), hasTime: comps?.hour != nil)
                if Self.isDue(due, on: day, isToday: isToday, calendar: cal) { return base }
                guard let rule = Self.repeatRule(r), Self.occurs(on: day, first: due, rule: rule, calendar: cal) else { return nil }
                let t = cal.dateComponents([.hour, .minute], from: due)
                let at = cal.date(bySettingHour: t.hour ?? 0, minute: t.minute ?? 0, second: 0, of: day) ?? day
                return Todo(id: base.id + "@\(Int(day.timeIntervalSince1970))", title: base.title, due: at,
                            color: base.color, hasTime: base.hasTime, projected: true)
            }
            .sorted { ($0.due ?? .distantPast) < ($1.due ?? .distantPast) }
            .suffix(50)   // the latest 50 (very old overdue ones drop first)
            DispatchQueue.main.async { if self?.selectedDay == day { self?.dayTodos = Array(todos) } }
        }
    }

    private static func repeatRule(_ r: EKReminder) -> Repeat? {
        guard let rule = r.recurrenceRules?.first else { return nil }
        let unit: Repeat.Unit
        switch rule.frequency {
        case .daily: unit = .day
        case .weekly: unit = .week
        case .monthly: unit = .month
        case .yearly: unit = .year
        @unknown default: return nil
        }
        // "2nd Tuesday" comes either as a week number on the day or as a set position over plain days.
        let days = rule.daysOfTheWeek ?? []
        let count = rule.recurrenceEnd.map(\.occurrenceCount).flatMap { $0 > 0 ? $0 : nil }
        return Repeat(unit: unit, interval: max(1, rule.interval),
                      weekdays: days.filter { $0.weekNumber == 0 }.map { $0.dayOfTheWeek.rawValue },
                      nthWeekdays: days.filter { $0.weekNumber != 0 }.map { .init(weekday: $0.dayOfTheWeek.rawValue, n: $0.weekNumber) },
                      monthDays: (rule.daysOfTheMonth ?? []).map(\.intValue),
                      setPositions: (rule.setPositions ?? []).map(\.intValue),
                      months: (rule.monthsOfTheYear ?? []).map(\.intValue),
                      end: rule.recurrenceEnd?.endDate, count: count, weekStart: rule.firstDayOfTheWeek)
    }

    /// Whether a reminder first due on `first` and repeating by `rule` comes up again on `day` (after its first day).
    static func occurs(on day: Date, first: Date, rule: Repeat, calendar cal: Calendar) -> Bool {
        let d0 = cal.startOfDay(for: first), d = cal.startOfDay(for: day)
        guard d > d0, rule.end.map({ d <= $0 }) ?? true else { return false }
        if let count = rule.count {
            // Count the times from the first due (#1) up to this day; stop as soon as the limit is passed.
            var once = rule; once.count = nil
            guard occurs(on: d, first: d0, rule: once, calendar: cal) else { return false }
            var n = 1, x = d0
            while let next = cal.date(byAdding: .day, value: 1, to: x), next <= d {
                x = next
                if occurs(on: x, first: d0, rule: once, calendar: cal) { n += 1; if n > count { return false } }
            }
            return true
        }
        func diff(_ c: Calendar.Component) -> Int { cal.dateComponents([c], from: d0, to: d).value(for: c) ?? 0 }
        let dom = cal.component(.day, from: d)
        let lastDom = cal.range(of: .day, in: .month, for: d)?.count ?? 31
        switch rule.unit {
        case .day:
            return diff(.day) % rule.interval == 0
        case .week:
            // "Every 2 weeks" counts weeks the way the rule does, from its own first weekday.
            var cal = cal
            if (1...7).contains(rule.weekStart) { cal.firstWeekday = rule.weekStart }
            guard let w0 = cal.dateInterval(of: .weekOfYear, for: d0)?.start, let w = cal.dateInterval(of: .weekOfYear, for: d)?.start else { return false }
            let weeks = (cal.dateComponents([.day], from: w0, to: w).day ?? 0) / 7
            let days = rule.weekdays.isEmpty ? [cal.component(.weekday, from: d0)] : rule.weekdays
            return weeks % rule.interval == 0 && days.contains(cal.component(.weekday, from: d))
        case .month:
            let months = (cal.component(.year, from: d) - cal.component(.year, from: d0)) * 12 + cal.component(.month, from: d) - cal.component(.month, from: d0)
            return months % rule.interval == 0 && monthDayMatches(d, first: d0, rule: rule, calendar: cal)
        case .year:
            let years = cal.component(.year, from: d) - cal.component(.year, from: d0)
            let months = rule.months.isEmpty ? [cal.component(.month, from: d0)] : rule.months
            guard years % rule.interval == 0, months.contains(cal.component(.month, from: d)) else { return false }
            let byWeekday = !rule.weekdays.isEmpty || !rule.nthWeekdays.isEmpty
            return byWeekday || !rule.monthDays.isEmpty ? monthDayMatches(d, first: d0, rule: rule, calendar: cal)
                : dom == cal.component(.day, from: d0)
        }
    }

    /// Whether `d` is one of the rule's days within its month: by weekday ("2nd Tuesday", "every Monday") or by day
    /// number, then narrowed by set positions ("the last of Mon–Fri").
    private static func monthDayMatches(_ d: Date, first d0: Date, rule: Repeat, calendar cal: Calendar) -> Bool {
        let dom = cal.component(.day, from: d)
        let lastDom = cal.range(of: .day, in: .month, for: d)?.count ?? 31
        let byWeekday = !rule.weekdays.isEmpty || !rule.nthWeekdays.isEmpty
        let wanted = rule.monthDays.isEmpty ? [cal.component(.day, from: d0)] : rule.monthDays
        let firstWeekday = cal.component(.weekday, from: d) - (dom - 1) % 7   // weekday of the 1st, maybe ≤ 0
        func matches(_ day: Int) -> Bool {
            if byWeekday {
                let wd = ((firstWeekday - 1 + day - 1) % 7 + 7) % 7 + 1
                return rule.weekdays.contains(wd) || rule.nthWeekdays.contains { nth in
                    nth.weekday == wd && (nth.n > 0 ? (day - 1) / 7 + 1 == nth.n : (lastDom - day) / 7 + 1 == -nth.n)
                }
            }
            // A day past the month's end (31st in a 30-day month) is skipped, like Reminders does.
            return wanted.contains { $0 == day || ($0 == -1 && day == lastDom) }
        }
        guard !rule.setPositions.isEmpty else { return matches(dom) }
        let days = (1...lastDom).filter(matches)
        return rule.setPositions.contains { p in
            let i = p > 0 ? p - 1 : days.count + p
            return days.indices.contains(i) && days[i] == dom
        }
    }

    /// EventKit's due-date range includes its end, so an all-day reminder for the next day (due at its 00:00) would
    /// also show on this one: keep only those due within the day (today: or earlier, still not done).
    static func isDue(_ due: Date?, on day: Date, isToday: Bool, calendar: Calendar) -> Bool {
        guard let due = due, let end = calendar.date(byAdding: .day, value: 1, to: day) else { return false }
        return due < end && (isToday || due >= day)
    }

    func requestAccess() {
        store.requestFullAccessToEvents { [weak self] granted, _ in
            DispatchQueue.main.async { if granted { self?.start(); self?.reload() } else { self?.authorized = false } }
        }
    }

    func reload() {
        refreshUpcoming()
        loadPage()
        loadMonth()
    }

    /// The next hours' timed events (collapsed-island countdown, meeting alerts).
    private func refreshUpcoming() {
        now = Date()
        rollOverDay()
        let end = Calendar.current.date(byAdding: .hour, value: 18, to: now) ?? now
        let pred = store.predicateForEvents(withStart: now.addingTimeInterval(-Self.graceSeconds), end: end, calendars: nil)
        items = store.events(matching: pred)
            .filter { !$0.isAllDay && $0.endDate > now
                && Self.attending(status: $0.status, mine: $0.attendees?.first(where: \.isCurrentUser)?.participantStatus) }
            .sorted { $0.startDate < $1.startDate }
            .prefix(12)
            .map(Self.item)
        announceStarts()
    }

    /// A cancelled meeting, or one the user declined, is not counted down to or announced (the day's list still has it).
    static func attending(status: EKEventStatus, mine: EKParticipantStatus?) -> Bool {
        status != .canceled && mine != .declined
    }

    /// After midnight a page left on "today" moves to the new today (and its month), instead of staying on yesterday.
    private func rollOverDay() {
        let cal = Calendar.current
        let newToday = cal.startOfDay(for: now)
        guard newToday != today else { return }
        if selectedDay == today { selectedDay = newToday }
        if let oldMonth = cal.dateInterval(of: .month, for: today)?.start, shownMonth == oldMonth,
           let newMonth = cal.dateInterval(of: .month, for: newToday)?.start { shownMonth = newMonth }
        today = newToday
        announced.removeAll()
    }

    /// Days of the shown month with an event or an open reminder (dots in the mini calendar).
    private func loadMonth() {
        let cal = Calendar.current
        let month = shownMonth
        guard let end = cal.date(byAdding: .month, value: 1, to: month) else { return }
        let eventDays = authorized
            ? Self.daysCovered(store.events(matching: store.predicateForEvents(withStart: month, end: end, calendars: nil))
                .map { ($0.startDate, $0.endDate) }, month: month, end: end, calendar: cal)
            : []
        // With reminders the dots are set once, when both are known (no flicker every reload).
        guard remindersAuthorized else { busyDays = eventDays; return }
        store.fetchReminders(matching: store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: end, calendars: nil)) { [weak self] found in
            let monthDays = Self.monthCells(month, calendar: cal).compactMap { $0 }
            var days = Set<Int>()
            for r in found ?? [] {
                guard let due = r.dueDateComponents.flatMap({ cal.date(from: $0) }) else { continue }
                if due >= month && due < end { days.insert(cal.component(.day, from: due)) }
                guard let rule = Self.repeatRule(r) else { continue }
                for n in monthDays where !days.contains(n) {
                    if let d = cal.date(byAdding: .day, value: n - 1, to: month), Self.occurs(on: d, first: due, rule: rule, calendar: cal) { days.insert(n) }
                }
            }
            DispatchQueue.main.async { if self?.shownMonth == month { self?.busyDays = eventDays.union(days) } }
        }
    }

    /// Days of the month (`month` ..< `end`) that events touch: every day of a multi-day event, also one that began
    /// last month. An end at midnight (all-day events end at the next day's 00:00) does not mark that day.
    static func daysCovered(_ spans: [(Date, Date)], month: Date, end: Date, calendar cal: Calendar) -> Set<Int> {
        var days = Set<Int>()
        for (start, stop) in spans {
            let to = min(max(stop, start.addingTimeInterval(1)), end)   // a zero-length event still marks its day
            var d = cal.startOfDay(for: max(start, month))
            while d < to {
                days.insert(cal.component(.day, from: d))
                guard let next = cal.date(byAdding: .day, value: 1, to: d) else { break }
                d = next
            }
        }
        return days
    }

    /// The mini calendar's cells for the month starting at `month`: nil pads the first week, then 1…days.
    static func monthCells(_ month: Date, calendar: Calendar = .current) -> [Int?] {
        guard let days = calendar.range(of: .day, in: .month, for: month)?.count else { return [] }
        let lead = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        return Array(repeating: nil, count: lead) + (1...days).map { $0 }
    }

    private static func item(_ e: EKEvent) -> Item {
        Item(id: CalendarEdits.key(e), title: e.title ?? String(localized: "（無標題）"),
             start: e.startDate, end: e.endDate,
             color: Color(nsColor: e.calendar?.color ?? .systemBlue),
             joinURL: meetingLink(url: e.url, location: e.location, notes: e.notes), allDay: e.isAllDay,
             editable: CalendarEdits.isEditable(e), repeats: e.hasRecurrenceRules || e.isDetached)
    }

    /// Events of the selected day.
    private func loadPage() {
        loadTodos()
        guard authorized else { return }
        let dayEnd = Calendar.current.date(byAdding: .day, value: 1, to: selectedDay) ?? selectedDay
        dayItems = store.events(matching: store.predicateForEvents(withStart: selectedDay, end: dayEnd, calendars: nil))
            .sorted { ($0.isAllDay ? 0 : 1, $0.startDate) < ($1.isAllDay ? 0 : 1, $1.startDate) }
            .prefix(30).map(Self.item)
    }

    /// Adds an event to the default calendar. The title is trimmed and capped; returns false if nothing was saved.
    @discardableResult
    func addEvent(title: String, start: Date, minutes: Int) -> Bool {
        let t = Self.cleanTitle(title)
        guard authorized, !t.isEmpty, (5...24 * 60).contains(minutes) else { return false }
        guard let calendar = store.defaultCalendarForNewEvents else { Self.cannotSave(); return false }   // only read-only calendars, say
        let e = EKEvent(eventStore: store)
        e.title = t
        e.startDate = start
        e.endDate = start.addingTimeInterval(TimeInterval(minutes * 60))
        e.calendar = calendar
        do { try store.save(e, span: .thisEvent) } catch { Self.cannotSave(); return false }
        reload()
        return true
    }

    /// Saves what was changed in the draft to its event as it is now, also if its length was changed elsewhere meanwhile.
    /// False (and a notice) if nothing was saved.
    func change(_ i: Item, by draft: EventDraft, calendar: Calendar) -> Bool {
        edit(i) { e in
            let to = CalendarEdits.span(start: e.startDate, end: e.endDate, allDay: e.isAllDay, opened: draft.openedOn, day: draft.day,
                                        time: draft.start, minutes: draft.newLength, calendar: calendar)
            try CalendarEdits.change(e, title: draft.newTitle, start: to.start, end: to.end, in: store)
        }
    }
    /// Deletes this occurrence.
    func delete(_ i: Item) -> Bool { edit(i) { try CalendarEdits.delete($0, in: store) } }

    private func edit(_ i: Item, _ change: (EKEvent) throws -> Void) -> Bool {
        defer { reload() }
        guard authorized, let e = CalendarEdits.find(i.id, start: i.start, end: i.end, in: store) else { Self.cannotSave(); return false }
        do { try change(e) } catch { Self.cannotSave(); return false }
        return true
    }

    static func cleanTitle(_ s: String, limit: Int = 200) -> String {
        String(s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
    }

    /// The next meeting worth showing in the collapsed island, if one starts within `leadSeconds` (or just started).
    var upcoming: Item? { AppSettings.shared.meetingAlerts ? Self.upcoming(in: items, now: now) : nil }

    static func upcoming(in items: [Item], now: Date) -> Item? {
        items.first { $0.start.timeIntervalSince(now) <= leadSeconds && now.timeIntervalSince($0.start) <= graceSeconds && $0.end > now }
    }

    /// "8 分鐘後" / "2 小時 31 分後" / "進行中"; `short` ("8 分") for the island's narrow wing.
    static func countdown(to start: Date, now: Date, short: Bool = false) -> String {
        let m = Int((start.timeIntervalSince(now) / 60).rounded(.up))
        if m >= 60, !short { return String(localized: "\(m / 60) 小時 \(m % 60) 分後") }
        return m <= 0 ? String(localized: "進行中") : short ? String(localized: "\(m) 分") : String(localized: "\(m) 分鐘後")
    }

    /// Meeting links are opened in the browser, so only plain https links are accepted.
    static func meetingLink(url: URL?, location: String?, notes: String?) -> URL? {
        let known = ["zoom.us", "meet.google.com", "teams.microsoft.com", "webex.com", "facetime.apple.com"]
        func isMeeting(_ u: URL) -> Bool {
            guard u.scheme?.lowercased() == "https", let h = u.host?.lowercased() else { return false }
            return known.contains { h == $0 || h.hasSuffix("." + $0) }
        }
        if let u = url, isMeeting(u) { return u }
        let text = [location, notes].compactMap { $0 }.joined(separator: "\n")
        guard !text.isEmpty, let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        return det.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url).first(where: isMeeting)
    }

    func join(_ item: Item) {
        guard let u = item.joinURL, u.scheme?.lowercased() == "https" else { return }
        NSWorkspace.shared.open(u)
    }

    /// The add form's first suggestion: today the next half hour, another day 9:00. In today's last half hour that would
    /// be midnight, which the form (it keeps the day) would save as 00:00 this morning: suggest the current minute then.
    static func defaultStart(on day: Date, now: Date, calendar: Calendar = .current) -> Date {
        guard calendar.isDate(day, inSameDayAs: now) else {
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
        }
        let m = calendar.component(.minute, from: now)
        let next = calendar.date(byAdding: .minute, value: (30 - m % 30) % 30, to: now) ?? now
        return calendar.isDate(next, inSameDayAs: now) ? next : now
    }

    /// One notice when a meeting starts.
    private func announceStarts() {
        guard AppSettings.shared.meetingAlerts else { return }
        for i in items where !announced.contains(i.id) && i.start <= now && now.timeIntervalSince(i.start) < 60 {
            announced.insert(i.id)
            NoticeCenter.shared.post(IslandNotice(icon: "calendar", tint: i.color, title: String(localized: "會議開始"),
                                                  detail: i.title, trailing: String(localized: "現在")), seconds: 6)
        }
    }
}

/// The new event being typed. It outlives the form (Esc, another app in front, another page), so opening the form
/// again goes on where it stopped; only saving and 取消 end it. In memory only. Changing an event has a draft of its own.
final class EventDraft: ObservableObject {
    static let shared = EventDraft()
    static let edit = EventDraft()   // the changes being made to `target`
    @Published var title = ""
    @Published var start = Date()
    @Published var minutes = 30
    /// The day it will be saved on: only the month beside its form changes it, not another display's or midnight.
    @Published var day = Date()

    func open(suggesting start: Date) {
        if CalendarService.cleanTitle(title).isEmpty { title = ""; self.start = start; minutes = 30 }
    }
    func clear() { title = ""; target = nil }

    private(set) var target: CalendarService.Item?
    private(set) var openedOn = Date()   // the day it was picked from: choosing another `day` moves it
    /// What was changed in `target`; nil: nothing.
    var newTitle: String? { title == target?.title ? nil : CalendarService.cleanTitle(title, limit: target == nil ? 200 : .max) }
    var newLength: Int? { target.map { CalendarEdits.length($0.start, $0.end) } == minutes ? nil : minutes }
    /// An event needs a name, but one that has none may keep it that way.
    var canSave: Bool { newTitle?.isEmpty != true }
    func open(_ i: CalendarService.Item, on day: Date) {
        openedOn = day; self.day = day
        guard target != i else { return }
        target = i; title = i.title; start = i.start; minutes = CalendarEdits.length(i.start, i.end)
    }
}

/// The expanded "行事曆" page: the system's month calendar on the left, the selected day's events (and a form to add
/// one) on the right.
struct CalendarPageView: View {
    @ObservedObject private var cal = CalendarService.shared
    @ObservedObject private var newDraft = EventDraft.shared
    @ObservedObject private var editDraft = EventDraft.edit
    @EnvironmentObject private var geom: NotchGeometry   // this display's island
    private enum Form: Equatable { case add, edit, delete(CalendarService.Item) }
    @State private var form: Form?
    @State private var failed = false
    @FocusState private var titleFocused: Bool
    private let calendar = Calendar.current

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            MiniMonth { day in
                if form == .add { newDraft.day = day } else if form == .edit { editDraft.day = day } else { return }
                failed = false   // it was about the other day
            }
            .frame(width: 200)
            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1).padding(.vertical, 4)
            Group {
                if !cal.authorized { accessPrompt }
                else {
                    switch form {
                    case .add: eventForm(newDraft).transition(Self.formIn)
                    case .edit: eventForm(editDraft).transition(Self.formIn)
                    case .delete(let i): deleteForm(i).transition(Self.formIn)
                    case nil: eventsSide.transition(.move(edge: .leading).combined(with: .opacity))
                    }
                }
            }
            .animation(Motion.standard, value: form)
        }
        .padding(.horizontal, 22).padding(.top, 2).padding(.bottom, 6)
        .environment(\.colorScheme, .dark)
        .onAppear { cal.start(); if cal.authorized || cal.remindersAuthorized { cal.reload() } }
        .onDisappear { if form != nil { show(nil) } }   // only its own: the next page's form may have the keyboard already
        .onChange(of: geom.isExpanded) { show(nil) }   // reopened before it had faded out: this same view comes back
    }

    private var accessPrompt: some View {
        VStack(spacing: 8) {
            Image(systemName: "calendar.badge.clock").font(.system(size: 22)).foregroundColor(.white.opacity(0.6))
            Text(cal.status == .denied || cal.status == .restricted
                 ? "沒有行事曆權限，可到「系統設定 › 隱私權與安全性 › 行事曆」開啟"
                 : "允許後可在這裡看到每天的行程，新增、修改與刪除行程，並在會議前提醒")
                .font(.system(size: 11)).foregroundColor(.white.opacity(0.6)).multilineTextAlignment(.center)
            if cal.status == .notDetermined {
                Button { cal.requestAccess() } label: {
                    Text("允許使用行事曆").font(.system(size: 12, weight: .bold)).foregroundColor(.black)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(Capsule().fill(Color.flatGreen)).contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Events of the day

    private var eventsSide: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(dayTitle).font(.system(size: 12, weight: .bold)).foregroundColor(.white.opacity(0.9))
                Spacer()
                Button { show(.add) } label: {
                    Label("新增", systemImage: "plus").font(.system(size: 11, weight: .semibold)).foregroundColor(.black)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.white.opacity(0.9))).contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            if cal.dayItems.isEmpty && cal.dayTodos.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "calendar").font(.system(size: 22)).foregroundColor(.white.opacity(0.55))
                    Text(cal.remindersAuthorized ? "這天沒有行程和提醒事項" : "這天沒有行程").font(.system(size: 11)).foregroundColor(.white.opacity(0.55))
                    remindersButton
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 5) {
                        ForEach(cal.dayItems) { row($0) }
                        ForEach(cal.dayTodos) { todoRow($0).transition(.opacity.combined(with: .move(edge: .leading))) }
                        remindersButton
                    }
                    .animation(Motion.standard, value: cal.dayTodos)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Asks for Reminders access only when the user taps it.
    @ViewBuilder private var remindersButton: some View {
        if cal.reminderStatus == .notDetermined {
            Button { cal.requestReminderAccess() } label: {
                Label("一併顯示提醒事項", systemImage: "checklist").font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.orange).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.top, 2)
        }
    }

    /// A reminder: tap the circle to mark it done in the Reminders app.
    private func todoRow(_ t: CalendarService.Todo) -> some View {
        let overdue = !t.projected && (t.due.map { $0 < (t.hasTime ? cal.now : calendar.startOfDay(for: cal.now)) } ?? false)
        return HStack(spacing: 8) {
            if t.projected {
                // A later repeat: completing it here would tick off the current one instead.
                Image(systemName: "repeat").font(.system(size: 11, weight: .semibold))
                    .foregroundColor(t.color.opacity(0.8)).frame(width: 18, height: 18).help("重複的提醒事項")
            } else {
                Button { withAnimation(Motion.standard) { cal.complete(t) } } label: {
                    Image(systemName: "circle").font(.system(size: 14, weight: .medium)).foregroundColor(t.color)
                        .frame(width: 18, height: 18).contentShape(Circle())
                }
                .buttonStyle(.plain).named("標示為完成")
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(t.title).font(.system(size: 12, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                if let d = t.due {
                    Text(overdue ? String(localized: "逾期・\(d.formatted(.dateTime.month().day()))")
                         : (t.projected ? String(localized: "重複・") : "") + (t.hasTime ? d.formatted(date: .omitted, time: .shortened) : String(localized: "提醒事項")))
                        .font(.system(size: 10)).monospacedDigit().foregroundColor(overdue ? .red.opacity(0.85) : .white.opacity(0.55))
                }
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
    }

    private var dayTitle: String {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("MMMMdEEEE")
        return (calendar.isDateInToday(cal.selectedDay) ? String(localized: "今天・") : "") + f.string(from: cal.selectedDay)
    }

    private func row(_ i: CalendarService.Item) -> some View {
        let past = i.end < cal.now
        return HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(i.color).frame(width: 3, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(i.title).font(.system(size: 12, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                Text(i.allDay ? "整天" : "\(i.start.formatted(date: .omitted, time: .shortened)) – \(i.end.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 10)).monospacedDigit().foregroundColor(.white.opacity(0.55))
            }
            Spacer(minLength: 4)
            if !i.allDay, i.start > cal.now, i.start.timeIntervalSince(cal.now) < 3 * 3600 {
                Text(CalendarService.countdown(to: i.start, now: cal.now)).font(.system(size: 10, weight: .medium)).foregroundColor(i.color)
            }
            if i.joinURL != nil, !past {
                Button { cal.join(i) } label: {
                    Text("加入").font(.system(size: 10, weight: .bold)).foregroundColor(.black)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.flatGreen)).contentShape(Capsule())
                }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
        .opacity(past ? 0.45 : 1)
        .modifier(EventActions(editable: i.editable, edit: { edit(i) }, delete: { show(.delete(i)) }))
    }

    // MARK: Add, change or delete an event

    private static let formIn = AnyTransition.move(edge: .trailing).combined(with: .opacity)

    /// The same form for a new event and for changing one (`draft.target`).
    private func eventForm(_ draft: EventDraft) -> some View {
        @ObservedObject var draft = draft
        let target = draft.target, allDay = target?.allDay == true
        let day = draft.day.formatted(.dateTime.month().day().weekday())
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                heading(target == nil ? "新增到 \(day)" : "修改・\(day)", failure: "無法儲存到 \(day)")
                Spacer(minLength: 4)
                if let target {
                    Button { show(.delete(target)) } label: {
                        Image(systemName: "trash").font(.system(size: 11, weight: .semibold)).foregroundColor(.flatRose)
                            .frame(width: 22, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).named("刪除行程")
                }
            }
            HStack(spacing: 6) {
                TextField("行程名稱", text: $draft.title)
                    .textFieldStyle(.plain).font(.system(size: 13))
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.1)))
                    .focused($titleFocused)
                    .onSubmit { save(draft) }
                if !allDay {
                    TimerButton(icon: "minus", name: "早 15 分鐘", size: 25) { draft.start = CalendarEdits.quarter(draft.start, by: -1, calendar: calendar) }
                        .buttonRepeatBehavior(.enabled)
                    IslandTimeField(time: $draft.start).fixedSize()
                    TimerButton(icon: "plus", name: "晚 15 分鐘", size: 25) { draft.start = CalendarEdits.quarter(draft.start, by: 1, calendar: calendar) }
                        .buttonRepeatBehavior(.enabled)
                }
            }
            if !allDay {
                IslandSegmented(selection: $draft.minutes, options: CalendarEdits.lengths(with: target.map { CalendarEdits.length($0.start, $0.end) } ?? 30)
                    .map { ($0, Self.lengthLabel($0)) }, compact: true)
                    .accessibilityElement(children: .contain).accessibilityLabel(Text("行程長度"))
            }
            HStack(spacing: 10) {
                if allDay { Text("整天").font(.system(size: 11)).foregroundColor(.white.opacity(0.55)) }
                Spacer(minLength: 0)
                cancelButton { draft.clear() }
                Button { save(draft) } label: {
                    Text(target == nil ? "加入行程" : "儲存").font(.system(size: 11, weight: .bold)).foregroundColor(.black)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(Color.flatGreen)).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!draft.canSave).opacity(draft.canSave ? 1 : 0.4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// "45 分", "1.5 小時"; an event's own odd length as "1:40".
    static func lengthLabel(_ m: Int) -> String {
        m < 60 ? String(localized: "\(m) 分") : m % 30 == 0 ? String(localized: "\(Double(m) / 60, specifier: "%g") 小時") : String(format: "%d:%02d", m / 60, m % 60)
    }

    /// A form's first line: always with the day it is about, also after a failure (the island's notices only show while it is collapsed).
    private func heading(_ title: LocalizedStringKey, failure: LocalizedStringKey) -> some View {
        Text(failed ? failure : title).lineLimit(1).minimumScaleFactor(0.8)
            .font(.system(size: 12, weight: .bold)).foregroundColor(failed ? .orange : .white.opacity(0.9))
    }

    private func cancelButton(_ first: @escaping () -> Void = {}) -> some View {
        Button { first(); show(nil) } label: {
            Text("取消").font(.system(size: 11)).foregroundColor(.white.opacity(0.6)).padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func deleteForm(_ i: CalendarService.Item) -> some View {
        let day = i.start.formatted(.dateTime.month().day().weekday())
        return VStack(alignment: .leading, spacing: 8) {
            heading("要刪除 \(day) 的行程嗎？", failure: "無法刪除 \(day) 的行程")
            row(i).allowsHitTesting(false)
            HStack(spacing: 8) {
                if i.repeats { Text("只刪除這一次").font(.system(size: 11)).foregroundColor(.white.opacity(0.55)).lineLimit(1) }
                Spacer(minLength: 0)
                cancelButton()
                Button { delete(i) } label: {
                    Text("刪除").font(.system(size: 11, weight: .bold)).foregroundColor(.white)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(Color.flatRed)).contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func show(_ f: Form?) {
        let typing = f == .add || f == .edit
        if f == .add { newDraft.day = cal.selectedDay; newDraft.open(suggesting: CalendarService.defaultStart(on: cal.selectedDay, now: Date(), calendar: calendar)) }
        // The delete question too: with the keyboard the island stays open, wherever the pointer was on the menu.
        NotchPanel.acceptKeyboard(f != nil, on: geom)
        failed = false
        withAnimation(Motion.standard) { form = f }
        if typing { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { titleFocused = true } }
    }

    private func edit(_ i: CalendarService.Item) {
        editDraft.open(i, on: cal.selectedDay)
        show(.edit)
    }

    private func save(_ draft: EventDraft) {
        guard draft.canSave else { return }
        // The day comes from the month beside the form, the time from the form.
        if let i = draft.target {
            guard cal.change(i, by: draft, calendar: calendar) else { failed = true; return }
        } else {
            let hm = calendar.dateComponents([.hour, .minute], from: draft.start)
            let start = calendar.date(bySettingHour: hm.hour ?? 9, minute: hm.minute ?? 0, second: 0, of: draft.day) ?? draft.start
            guard cal.addEvent(title: draft.title, start: start, minutes: draft.minutes) else { failed = true; return }
        }
        draft.clear()
        done()
    }

    private func delete(_ i: CalendarService.Item) {
        guard cal.delete(i) else { failed = true; return }
        if editDraft.target?.id == i.id { editDraft.clear() }
        done()
    }

    private func done() {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        show(nil)
    }
}

/// The system's time field (typing, arrow keys, 12 or 24 hours as the user has it) without its frame, in the island's look.
private struct IslandTimeField: View {
    @Binding var time: Date
    var body: some View {
        Field(time: $time).fixedSize()
            .padding(.horizontal, 7).frame(height: 25)
            .background(Capsule().fill(Color.white.opacity(0.1)))
    }

    private struct Field: NSViewRepresentable {
        @Binding var time: Date
        func makeCoordinator() -> Coordinator { Coordinator() }
        func makeNSView(context: Context) -> NSDatePicker {
            let p = NSDatePicker()
            p.datePickerStyle = .textField
            p.datePickerElements = .hourMinute
            p.isBezeled = false; p.isBordered = false; p.drawsBackground = false
            p.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            p.textColor = .white
            p.focusRingType = .none
            p.setAccessibilityLabel(String(localized: "開始時間"))
            p.target = context.coordinator
            p.action = #selector(Coordinator.changed(_:))
            return p
        }
        func updateNSView(_ p: NSDatePicker, context: Context) {
            context.coordinator.set = { time = $0 }
            if p.dateValue != time { p.dateValue = time }
        }
        final class Coordinator: NSObject {
            var set: (Date) -> Void = { _ in }
            @objc func changed(_ p: NSDatePicker) { set(p.dateValue) }
        }
    }
}

/// A click changes the event, a right-click offers both. Nothing on events that cannot be changed here.
private struct EventActions: ViewModifier {
    let editable: Bool, edit: () -> Void, delete: () -> Void

    func body(content: Content) -> some View {
        if editable {
            content
                .contentShape(Rectangle())
                .onTapGesture(perform: edit)
                .help("點一下修改，按右鍵可以刪除")
                .contextMenu { Button("修改行程", action: edit); Button("刪除行程", action: delete) }
                .accessibilityAction(named: Text("修改行程"), edit)
                .accessibilityAction(named: Text("刪除行程"), delete)
        } else { content }
    }
}

/// A month in the style of the macOS Calendar widget: red month name, today in a red disc, dots under busy days.
struct MiniMonth: View {
    /// Called with a day that was clicked, for the form beside it.
    let picked: (Date) -> Void
    @ObservedObject private var cal = CalendarService.shared
    private let calendar = Calendar.current
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(monthTitle).font(.system(size: 12, weight: .bold)).foregroundColor(.red)
                Spacer()
                arrow("chevron.left", "上個月", -1)
                arrow("chevron.right", "下個月", 1)
            }
            .padding(.horizontal, 3)
            LazyVGrid(columns: columns, spacing: 0) {
                ForEach(Array(weekdays.enumerated()), id: \.offset) { _, d in
                    Text(d).font(.system(size: 9, weight: .semibold)).foregroundColor(.white.opacity(0.55))
                }
                ForEach(Array(CalendarService.monthCells(cal.shownMonth).enumerated()), id: \.offset) { _, day in
                    if let day = day { cell(day) } else { Color.clear.frame(height: 16) }
                }
            }
        }
    }

    private func cell(_ day: Int) -> some View {
        let date = calendar.date(byAdding: .day, value: day - 1, to: cal.shownMonth) ?? cal.shownMonth
        let today = calendar.isDateInToday(date)
        let selected = calendar.isDate(date, inSameDayAs: cal.selectedDay)
        return Button { cal.selectedDay = calendar.startOfDay(for: date); picked(cal.selectedDay) } label: {
            Text("\(day)").font(.system(size: 10.5, weight: today || selected ? .bold : .medium)).monospacedDigit()
                .foregroundColor(today ? .white : selected ? .black : .white.opacity(0.9))
                .frame(width: 18, height: 16)
                .background(Circle().fill(today ? Color.red : selected ? Color.white.opacity(0.9) : .clear).frame(width: 17, height: 17))
                .overlay(alignment: .bottom) {
                    if cal.busyDays.contains(day) && !today && !selected {
                        Circle().fill(Color.white.opacity(0.5)).frame(width: 2.5, height: 2.5)   // inside its own cell: lower, it reads as the day below
                    }
                }
                .frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func arrow(_ icon: String, _ name: LocalizedStringKey, _ step: Int) -> some View {
        Button {
            withAnimation(Motion.standard) { cal.shownMonth = calendar.date(byAdding: .month, value: step, to: cal.shownMonth) ?? cal.shownMonth }
        } label: {
            Image(systemName: icon).font(.system(size: 10, weight: .bold)).foregroundColor(.white.opacity(0.6))
                .frame(width: 18, height: 16).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .named(name)
    }

    private var monthTitle: String {
        let f = DateFormatter()
        let thisYear = calendar.component(.year, from: cal.shownMonth) == calendar.component(.year, from: Date())
        f.setLocalizedDateFormatFromTemplate(thisYear ? "MMMM" : "yMMMM")
        return f.string(from: cal.shownMonth)
    }

    /// 日 一 二 … starting from the user's first weekday.
    private var weekdays: [String] {
        let s = calendar.veryShortStandaloneWeekdaySymbols
        return (0..<7).map { s[(calendar.firstWeekday - 1 + $0) % 7] }
    }
}
