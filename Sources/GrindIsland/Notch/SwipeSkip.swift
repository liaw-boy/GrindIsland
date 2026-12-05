import CoreGraphics

/// Two-finger horizontal swipe on the collapsed island: left = next track, right = previous track.
/// Pure accumulator, so the gesture rules are testable without a trackpad.
struct SwipeSkip {
    enum Action: Equatable { case next, previous }

    /// Finger travel (pt) needed before a swipe counts.
    static let threshold: CGFloat = 40

    private var dx: CGFloat = 0
    private var dy: CGFloat = 0

    mutating func begin() { dx = 0; dy = 0 }

    /// `fingerDX` / `fingerDY`: movement in the direction the fingers moved (positive = right / down).
    mutating func add(fingerDX: CGFloat, fingerDY: CGFloat) { dx += fingerDX; dy += fingerDY }

    /// Called when the fingers lift. Mostly-vertical or short movements do nothing.
    func end() -> Action? {
        guard abs(dx) >= Self.threshold, abs(dx) >= 2 * abs(dy) else { return nil }
        return dx < 0 ? .next : .previous
    }
}

/// Where a two-finger swipe on the open island goes: tabs in display order, and inside the paged tab (額度) its sides
/// first, so one swipe direction runs through everything; past the last tab it comes round to the first (and back).
enum IslandPaging {
    /// `order`: the tabs shown, in display order. `sides`: how many sides `pagedTab` has now (1 = a plain tab).
    static func target(order: [Int], tab: Int, side: Int, pagedTab: Int, sides: Int, next: Bool) -> (tab: Int, side: Int)? {
        // On a hidden tab (a notice opens its page even when hidden): go to the first tab shown.
        guard let i = order.firstIndex(of: tab) else { return order.first.map { ($0, 0) } }
        if tab == pagedTab, sides > 1 {
            let s = side + (next ? 1 : -1)
            if (0..<sides).contains(s) { return (tab, s) }
        }
        guard order.count > 1 else { return nil }
        let to = order[(i + (next ? 1 : -1) + order.count) % order.count]
        // Into the paged tab from the right: its last side, so going back retraces the way in.
        return (to, to == pagedTab && !next ? max(sides - 1, 0) : 0)
    }
}
