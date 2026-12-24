import AppKit
import SwiftUI

/// Redraws `content` `fps` times a second. `TimelineView` wakes the app at the screen's full rate (120 times a second)
/// whatever its schedule says, which cost about 4% CPU all the time music played; a display link keeps to its rate.
struct FrameTimeline<Content: View>: View {
    let fps: Float
    var paused = false
    @ViewBuilder let content: (Date) -> Content
    @State private var now = Date()

    var body: some View {
        content(now).background(FrameTicker(fps: fps, paused: paused) { now = Date() })
    }
}

private struct FrameTicker: NSViewRepresentable {
    let fps: Float
    let paused: Bool
    let tick: () -> Void

    func makeNSView(context: Context) -> TickView { TickView() }
    func updateNSView(_ v: TickView, context: Context) {
        v.fps = fps
        v.onTick = tick
        v.paused = paused
    }
}

/// The link belongs to the view, so it follows it to another display and ends with it.
final class TickView: NSView {
    var fps: Float = 30 { didSet { if fps != oldValue { setRate() } } }
    var onTick: () -> Void = {}
    var paused = false { didSet { link?.isPaused = paused } }
    private(set) var link: CADisplayLink?

    override func viewDidMoveToWindow() {
        link?.invalidate()   // it retains this view
        link = nil
        guard window != nil else { return }
        let l = displayLink(target: self, selector: #selector(tick))
        l.isPaused = paused
        l.add(to: .main, forMode: .common)
        link = l
        setRate()
    }
    private func setRate() { link?.preferredFrameRateRange = CAFrameRateRange(minimum: fps / 2, maximum: fps, preferred: fps) }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    @objc private func tick() { onTick() }
}
