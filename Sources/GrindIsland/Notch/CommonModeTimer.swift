import Foundation

extension Timer {
    /// A timer that keeps firing while a menu is open (e.g. the status bar menu) or a window is being dragged.
    /// `Timer.scheduledTimer` only runs in the default run-loop mode, which macOS pauses during those interactions.
    /// `tolerance`: a tenth of the interval if nil.
    @discardableResult
    static func commonModeTimer(interval: TimeInterval, repeats: Bool, tolerance: TimeInterval? = nil, block: @escaping (Timer) -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: repeats, block: block)
        if repeats { timer.tolerance = tolerance ?? interval / 10 }   // lets macOS wake the Mac once for several timers
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    /// For a clock that shows seconds: a tick a tenth of a second late can skip a second or hold one.
    static let clockTolerance: TimeInterval = 0.01
}
