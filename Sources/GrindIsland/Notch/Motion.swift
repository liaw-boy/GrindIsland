import AppKit
import SwiftUI

/// The app's one set of timings. With the system's Reduce Motion on, everything is a short fade: no bounce here, and
/// the transitions leave out their slides, zooms and blurs.
enum Motion {
    /// Replaced in tests.
    static var isReduced: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// The island growing out of the notch, with a little overshoot.
    static var open: Animation { pick(.spring(response: 0.46, dampingFraction: 0.72)) }
    static var close: Animation { pick(.spring(response: 0.35, dampingFraction: 0.86)) }
    /// Everything else that moves: pages, rows, highlights, covers.
    static var standard: Animation { pick(.spring(response: 0.32, dampingFraction: 0.85)) }
    /// The closed island and what is on it growing toward the pointer.
    static func swell(damping: CGFloat) -> Animation { pick(.spring(response: 0.3, dampingFraction: damping)) }
    /// Small answers to the pointer.
    static var quick: Animation { .easeOut(duration: 0.15) }
    /// Rings and percentages filling up to their value.
    static var fill: Animation { pick(.easeOut(duration: 0.35)) }
    static var lyric: Animation { pick(.easeInOut(duration: 0.34)) }

    /// How far a transition may move or blur.
    static func distance(_ d: CGFloat) -> CGFloat { isReduced() ? 0 : d }
    static func scale(_ s: CGFloat) -> CGFloat { isReduced() ? 1 : s }

    private static func pick(_ full: Animation) -> Animation { isReduced() ? .easeOut(duration: 0.2) : full }
}
