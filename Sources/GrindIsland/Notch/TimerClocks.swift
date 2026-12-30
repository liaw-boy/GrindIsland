import Foundation

/// Which clock of the 計時 page; also the order in which the collapsed island prefers them.
enum TimerKind: CaseIterable { case countdown, focus, stopwatch }

/// Counts down from a chosen length. Wall-clock like `FocusClock`, so sleep never makes it drift.
struct Countdown: Equatable {
    static let presets = [5, 10, 30, 60]   // minutes
    static let lengths: ClosedRange<TimeInterval> = 60...(24 * 3600)

    private(set) var length: TimeInterval = 5 * 60
    /// What it is for, when started from a saved one; "" otherwise.
    private(set) var name = ""
    private(set) var endsAt: Date?
    private(set) var pausedLeft: TimeInterval?
    /// It ran out and nothing was started since: the page keeps saying so, the notice only lasts seconds.
    private(set) var isDone = false

    var isRunning: Bool { endsAt != nil }
    var isActive: Bool { endsAt != nil || pausedLeft != nil }

    func remaining(at now: Date) -> TimeInterval {
        if let e = endsAt { return max(0, e.timeIntervalSince(now)) }
        return pausedLeft ?? (isDone ? 0 : length)
    }
    func progress(at now: Date) -> Double { 1 - remaining(at: now) / length }

    mutating func start(_ seconds: TimeInterval, name: String = "", at now: Date) {
        self = Countdown()
        length = seconds
        self.name = name
        endsAt = now.addingTimeInterval(seconds)
    }
    mutating func pause(at now: Date) {
        guard isRunning else { return }
        pausedLeft = remaining(at: now); endsAt = nil
    }
    mutating func resume(at now: Date) {
        guard let left = pausedLeft else { return }
        endsAt = now.addingTimeInterval(left); pausedLeft = nil
    }
    mutating func stop() { endsAt = nil; pausedLeft = nil; isDone = false }

    func canAdjust(minutes: Int) -> Bool { !isActive && Self.lengths.contains(length + TimeInterval(minutes * 60)) }
    /// Changes the length for the next start.
    mutating func adjust(minutes: Int) {
        guard canAdjust(minutes: minutes) else { return }
        length += TimeInterval(minutes * 60)
        name = ""
        isDone = false
    }

    mutating func rename(_ new: String) { name = new }

    /// True once, when the time is up.
    mutating func tick(at now: Date) -> Bool {
        guard let e = endsAt, now >= e else { return false }
        stop()
        isDone = true
        return true
    }
}

/// The user's own countdowns ("tea, 3 minutes"), kept in UserDefaults in the order they were added.
final class SavedCountdowns: ObservableObject {
    struct Item: Identifiable, Equatable {
        let name: String, minutes: Int
        var id: String { name }
        var length: TimeInterval { TimeInterval(minutes * 60) }
    }
    static let shared = SavedCountdowns()
    static let storeKey = "savedCountdowns"
    static let maxName = 20, maxItems = 20

    private let defaults: UserDefaults
    @Published private(set) var items: [Item] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for case let d as [String: Any] in defaults.array(forKey: Self.storeKey) ?? [] {
            guard let name = d["name"] as? String, let minutes = d["minutes"] as? Int, !items.contains(where: { $0.name == name }),
                  let new = Self.adding(name, minutes, to: items) else { continue }
            items = new
        }
    }

    /// The name being typed: kept when the form goes away unsaved (⌘-Tab, Esc), not across restarts.
    @Published var draft = ""

    static func cleanName(_ s: String) -> String {
        String(CalendarService.cleanTitle(s).prefix(maxName)).trimmingCharacters(in: .whitespaces)   // the cut may end on a space
    }

    /// The list with this one in it (in the place of one with the same name); nil if it is not valid or the list is full.
    private static func adding(_ name: String, _ minutes: Int, to items: [Item]) -> [Item]? {
        let item = Item(name: cleanName(name), minutes: minutes)
        guard !item.name.isEmpty, (1...24 * 60).contains(minutes) else { return nil }
        var out = items
        if let i = out.firstIndex(where: { $0.name == item.name }) { out[i] = item } else if out.count < maxItems { out.append(item) } else { return nil }
        return out
    }

    func contains(_ c: Countdown) -> Bool { items.contains { $0.name == c.name && $0.length == c.length } }
    func canSave(name: String, length: TimeInterval) -> Bool { Self.adding(name, Int(length / 60), to: items) != nil }
    @discardableResult
    func save(name: String, length: TimeInterval) -> Bool {
        guard let new = Self.adding(name, Int(length / 60), to: items) else { return false }
        store(new)
        return true
    }
    func remove(_ item: Item) { store(items.filter { $0 != item }) }
    func clear() { store([]) }

    private func store(_ new: [Item]) {
        items = new
        defaults.set(new.map { ["name": $0.name, "minutes": $0.minutes] as [String: Any] }, forKey: Self.storeKey)
    }
}

/// Counts up from zero.
struct Stopwatch: Equatable {
    private var startedAt: Date?
    private var banked: TimeInterval = 0   // from before the last pause

    var isRunning: Bool { startedAt != nil }
    var isActive: Bool { isRunning || banked > 0 }

    func elapsed(at now: Date) -> TimeInterval { banked + (startedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0) }

    mutating func start(at now: Date) { if startedAt == nil { startedAt = now } }
    mutating func pause(at now: Date) { banked = elapsed(at: now); startedAt = nil }
    mutating func reset() { self = Stopwatch() }
}
