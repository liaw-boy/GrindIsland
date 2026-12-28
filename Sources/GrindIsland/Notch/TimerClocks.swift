import Foundation

/// Which clock of the 計時 page; also the order in which the collapsed island prefers them.
enum TimerKind: CaseIterable { case countdown, focus, stopwatch }

/// Counts down from a chosen length. Wall-clock like `FocusClock`, so sleep never makes it drift.
struct Countdown: Equatable {
    static let presets = [5, 10, 30, 60]   // minutes
    static let lengths: ClosedRange<TimeInterval> = 60...(24 * 3600)

    private(set) var length: TimeInterval = 5 * 60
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

    mutating func start(_ seconds: TimeInterval, at now: Date) {
        self = Countdown()
        length = seconds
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
        isDone = false
    }

    /// True once, when the time is up.
    mutating func tick(at now: Date) -> Bool {
        guard let e = endsAt, now >= e else { return false }
        stop()
        isDone = true
        return true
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
