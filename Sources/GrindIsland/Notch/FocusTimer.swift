import Combine
import Foundation
import SwiftUI

/// Pomodoro-style focus timer: a focus block, then a break, counting cycles. The clock is a wall-clock end date,
/// so sleep or a busy main thread never makes it drift.
struct FocusClock: Equatable {
    enum Phase: Equatable { case focus, rest }
    struct Preset: Equatable, Identifiable {
        let focus: Int, rest: Int          // minutes
        var id: Int { focus }
        var label: String { "\(focus)/\(rest)" }
    }
    static let presets = [Preset(focus: 25, rest: 5), Preset(focus: 50, rest: 10), Preset(focus: 15, rest: 3)]

    var preset = presets[0]
    var phase = Phase.focus
    /// Set while running.
    var endsAt: Date?
    /// Set while paused (seconds left).
    var pausedLeft: TimeInterval?
    var cycles = 0

    /// Lit dots, in sets of four: the app runs for weeks, and one dot per cycle outgrew the page.
    var dots: Int { cycles == 0 ? 0 : (cycles - 1) % 4 + 1 }
    var isRunning: Bool { endsAt != nil }
    var isActive: Bool { endsAt != nil || pausedLeft != nil }
    var phaseLength: TimeInterval { TimeInterval((phase == .focus ? preset.focus : preset.rest) * 60) }

    func remaining(at now: Date) -> TimeInterval {
        if let e = endsAt { return max(0, e.timeIntervalSince(now)) }
        return pausedLeft ?? phaseLength
    }
    /// 0 at the start of the phase, 1 at its end.
    func progress(at now: Date) -> Double { 1 - remaining(at: now) / phaseLength }

    mutating func start(_ p: Preset, at now: Date) {
        preset = p; phase = .focus; pausedLeft = nil
        endsAt = now.addingTimeInterval(phaseLength)
    }
    mutating func pause(at now: Date) {
        guard let e = endsAt else { return }
        pausedLeft = max(0, e.timeIntervalSince(now)); endsAt = nil
    }
    mutating func resume(at now: Date) {
        guard let left = pausedLeft else { return }
        endsAt = now.addingTimeInterval(left); pausedLeft = nil
    }
    mutating func stop() { endsAt = nil; pausedLeft = nil; phase = .focus }

    /// Advances when the running phase is over: focus → rest (starts at once, counts a cycle), rest → stopped.
    /// Returns the phase that just ended.
    mutating func tick(at now: Date) -> Phase? {
        guard let e = endsAt, now >= e else { return nil }
        let ended = phase
        if phase == .focus {
            cycles += 1; phase = .rest; endsAt = now.addingTimeInterval(phaseLength)
        } else {
            stop()
        }
        return ended
    }

    static func format(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.up))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// The clocks of the 計時 page: focus timer, countdown and stopwatch. Each runs on its own; they share one ticker.
final class FocusTimer: ObservableObject {
    static let shared = FocusTimer()
    @Published private(set) var clock = FocusClock()
    @Published private(set) var countdown = Countdown()
    @Published private(set) var stopwatch = Stopwatch()
    /// The page's side, kept here because the page is rebuilt every time its tab opens.
    @Published var side = TimerKind.focus
    /// Ticks once a second while the timer is active, so views showing the time redraw.
    @Published private(set) var now = Date()
    private(set) var ticker: Timer?

    static let focusTint = Color(red: 1.0, green: 0.45, blue: 0.35)
    static let restTint = Color.flatBlue
    var tint: Color { clock.phase == .focus ? Self.focusTint : Self.restTint }

    func start(_ p: FocusClock.Preset) { clock.start(p, at: Date()); run() }
    func pause() { clock.pause(at: Date()); update() }
    func resume() { clock.resume(at: Date()); run() }
    func stop() { clock.stop(); update() }
    /// Ends the current phase now (focus → break, break → done).
    func skip() { if clock.endsAt != nil { clock.endsAt = Date() } else if clock.pausedLeft != nil { clock.resume(at: Date()); clock.endsAt = Date() }; fire(); if clock.isRunning { run() } }

    func renameCountdown(_ name: String) { countdown.rename(name) }
    func startCountdown(_ seconds: TimeInterval, name: String = "") { countdown.start(seconds, name: name, at: Date()); run() }
    func pauseCountdown() { countdown.pause(at: Date()); update() }
    func resumeCountdown() { countdown.resume(at: Date()); run() }
    func stopCountdown() { countdown.stop(); update() }
    func adjustCountdown(minutes: Int) { countdown.adjust(minutes: minutes) }

    func startStopwatch() { stopwatch.start(at: Date()); run() }
    func pauseStopwatch() { stopwatch.pause(at: Date()); update() }
    func resetStopwatch() { stopwatch.reset(); update() }

    /// The clock the collapsed island shows: a running one before a paused one, then in `TimerKind`'s order.
    static func pick(running: [TimerKind], active: [TimerKind]) -> TimerKind? {
        TimerKind.allCases.first(where: running.contains) ?? TimerKind.allCases.first(where: active.contains)
    }
    var shown: TimerKind? { Self.pick(running: TimerKind.allCases.filter(isRunning), active: TimerKind.allCases.filter(isActive)) }

    func isRunning(_ kind: TimerKind) -> Bool {
        switch kind {
        case .focus: return clock.isRunning
        case .countdown: return countdown.isRunning
        case .stopwatch: return stopwatch.isRunning
        }
    }
    func isActive(_ kind: TimerKind) -> Bool {
        switch kind {
        case .focus: return clock.isActive
        case .countdown: return countdown.isActive
        case .stopwatch: return stopwatch.isActive
        }
    }

    /// How a clock looks right now, on the page and on the collapsed island.
    struct Face {
        let icon: String
        let tint: Color
        let progress: Double
        let time: String
        let minutes: Int      // for the small ring beside the music
        let status: LocalizedStringKey
    }
    func face(_ kind: TimerKind) -> Face {
        switch kind {
        case .focus:
            let left = clock.remaining(at: now)
            return Face(icon: clock.phase == .focus ? "flame.fill" : "cup.and.saucer.fill", tint: tint,
                        progress: clock.isActive ? clock.progress(at: now) : 0,
                        time: FocusClock.format(left), minutes: Int((left / 60).rounded(.up)),
                        status: !clock.isActive ? "準備專注" : !clock.isRunning ? "已暫停" : clock.phase == .focus ? "專注中" : "休息中")
        case .countdown:
            let left = countdown.remaining(at: now)
            return Face(icon: "hourglass", tint: .flatAmber, progress: countdown.progress(at: now),
                        time: ScreenRecorder.elapsed(left.rounded(.up)), minutes: Int((left / 60).rounded(.up)),
                        status: countdown.isDone ? "時間到" : !countdown.isActive ? "準備倒數" : countdown.isRunning ? "倒數中" : "已暫停")
        case .stopwatch:
            let t = stopwatch.elapsed(at: now)
            return Face(icon: "stopwatch.fill", tint: .flatGreen,
                        progress: t.truncatingRemainder(dividingBy: 60) / 60,   // it has no end: one round a minute
                        time: ScreenRecorder.elapsed(t), minutes: Int(t / 60),
                        status: !stopwatch.isActive ? "準備計時" : stopwatch.isRunning ? "計時中" : "已暫停")
        }
    }

    private func run() {
        update()
        guard ticker == nil else { return }
        ticker = Timer.commonModeTimer(interval: 1, repeats: true, tolerance: Timer.clockTolerance) { [weak self] _ in self?.fire() }
    }

    private func fire() {
        if let ended = clock.tick(at: Date()) {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            NoticeCenter.shared.post(ended == .focus
                ? IslandNotice(icon: "cup.and.saucer.fill", tint: Self.restTint, title: String(localized: "專注完成"),
                               detail: String(localized: "休息 \(clock.preset.rest) 分鐘・已完成 \(clock.cycles) 輪"), trailing: "✓")
                : IslandNotice(icon: "flame.fill", tint: Self.focusTint, title: String(localized: "休息結束"),
                               detail: String(localized: "準備開始下一輪專注"), trailing: "✓"), seconds: 6)
        }
        // shortcut: ending together with the focus timer, only this notice is seen; queue notices if that ever matters.
        if countdown.tick(at: Date()) {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            NoticeCenter.shared.post(IslandNotice(icon: "hourglass", tint: .flatAmber, title: String(localized: "時間到"),
                                                  detail: countdown.name.isEmpty ? String(localized: "\(ScreenRecorder.elapsed(countdown.length)) 倒數結束")
                                                      : "\(countdown.name) · \(ScreenRecorder.elapsed(countdown.length))", trailing: "✓"), seconds: 10)
        }
        update()
    }

    private func update() {
        now = Date()
        if !TimerKind.allCases.contains(where: isRunning) { ticker?.invalidate(); ticker = nil }
    }
}

/// Progress ring with the phase colour (empty → full as the phase runs).
struct FocusRing: View {
    let progress: Double
    let tint: Color
    var lineWidth: CGFloat = 2.6

    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.22), lineWidth: lineWidth)
            Circle().trim(from: 0, to: progress)
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(progress > 0 ? 1 : 0)   // its round caps would leave a dot on an empty ring
        }
    }
}

/// The expanded "計時" page: a big ring with the time; beside it the switch between the clocks and the chosen one's controls.
struct TimerPage: View {
    @ObservedObject private var timer = FocusTimer.shared

    var body: some View {
        HStack(spacing: 28) {
            TimerDial(face: timer.face(timer.side), countsDown: timer.side != .stopwatch)
                .id(timer.side)   // another clock's time does not roll in from this one's
            VStack(alignment: .leading, spacing: timer.side == .countdown ? 6 : 9) {   // the countdown has a row more
                IslandSegmented(selection: $timer.side,
                                options: [(.focus, String(localized: "專注")), (.countdown, String(localized: "倒數")), (.stopwatch, String(localized: "計時器"))],
                                compact: true)
                switch timer.side {
                case .focus: FocusControls(timer: timer)
                case .countdown: CountdownControls(timer: timer)
                case .stopwatch: StopwatchControls(timer: timer)
                }
            }
            .frame(width: 220, height: 126, alignment: .topLeading)   // the same on every side, so the ring stays put
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Motion.standard, value: timer.clock)
        .animation(Motion.standard, value: timer.countdown)
        .animation(Motion.standard, value: timer.stopwatch)
    }
}

private struct TimerDial: View {
    let face: FocusTimer.Face
    let countsDown: Bool

    var body: some View {
        ZStack {
            FocusRing(progress: face.progress, tint: face.tint, lineWidth: 7)
            VStack(spacing: 2) {
                Text(face.time)
                    .font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundColor(.white)
                    .lineLimit(1).minimumScaleFactor(0.6)   // "1:30:00"
                    .contentTransition(.numericText(countsDown: countsDown))
                    .animation(Motion.standard, value: face.time)
                Text(face.status).font(.system(size: 11, weight: .medium)).foregroundColor(face.tint)
            }
            .frame(width: 92)
        }
        .frame(width: 118, height: 118)
    }
}

private struct FocusControls: View {
    @ObservedObject var timer: FocusTimer

    var body: some View {
        let c = timer.clock
        HStack(spacing: 6) {
            ForEach(FocusClock.presets) { p in
                TimerPill(label: p.label, on: c.preset == p, tint: timer.tint) { timer.start(p) }
                    .help("專注 \(p.focus) 分鐘・休息 \(p.rest) 分鐘")
            }
        }
        HStack(spacing: 10) {
            TimerButton(icon: c.isRunning ? "pause.fill" : "play.fill", name: c.isRunning ? "暫停" : c.pausedLeft != nil ? "繼續" : "開始專注", big: true) {
                if c.isRunning { timer.pause() } else if c.pausedLeft != nil { timer.resume() } else { timer.start(c.preset) }
            }
            TimerButton(icon: "forward.end.fill", name: c.phase == .focus ? "跳到休息" : "跳過休息", enabled: c.isActive) { timer.skip() }
            TimerButton(icon: "stop.fill", name: "結束計時", enabled: c.isActive) { timer.stop() }
        }
        HStack(spacing: 4) {
            ForEach(0..<4, id: \.self) { i in
                Circle().fill(i < c.dots ? FocusTimer.focusTint : Color.white.opacity(0.15)).frame(width: 7, height: 7)
            }
            Text("已完成 \(c.cycles) 輪").font(.system(size: 11)).foregroundColor(.white.opacity(0.55)).padding(.leading, 4)
        }
    }
}

private struct CountdownControls: View {
    @ObservedObject var timer: FocusTimer
    @ObservedObject private var saved = SavedCountdowns.shared
    @EnvironmentObject private var geom: NotchGeometry   // this display's island
    @State private var naming = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        let c = timer.countdown, isSaved = saved.contains(c)   // its name may have been removed since
        HStack(spacing: 6) {
            TimerButton(icon: "minus", name: "少 1 分鐘", size: 25, enabled: c.canAdjust(minutes: -1)) { timer.adjustCountdown(minutes: -1) }
                .buttonRepeatBehavior(.enabled)
            ForEach(Countdown.presets, id: \.self) { m in
                TimerPill(label: "\(m)", on: !isSaved && c.length == TimeInterval(m * 60), tint: .flatAmber) { timer.startCountdown(TimeInterval(m * 60)) }
                    .help("倒數 \(m) 分鐘").accessibilityLabel(Text("倒數 \(m) 分鐘"))
            }
            TimerButton(icon: "plus", name: "多 1 分鐘", size: 25, enabled: c.canAdjust(minutes: 1)) { timer.adjustCountdown(minutes: 1) }
                .buttonRepeatBehavior(.enabled)
        }
        HStack(spacing: 10) {
            TimerButton(icon: c.isRunning ? "pause.fill" : "play.fill", name: c.isRunning ? "暫停" : c.pausedLeft != nil ? "繼續" : "開始倒數", big: true) {
                if c.isRunning { timer.pauseCountdown() } else if c.pausedLeft != nil { timer.resumeCountdown() } else { timer.startCountdown(c.length, name: isSaved ? c.name : "") }
            }
            TimerButton(icon: "stop.fill", name: "結束倒數", enabled: c.isActive || c.isDone) { timer.stopCountdown() }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                TimerButton(icon: "minus", name: "少 1 小時", size: 25, enabled: c.canAdjust(minutes: -60)) { timer.adjustCountdown(minutes: -60) }
                    .buttonRepeatBehavior(.enabled)
                Text("1 小時").font(.system(size: 11, weight: .medium)).foregroundColor(.white.opacity(c.isActive ? 0.3 : 0.55)).fixedSize()
                TimerButton(icon: "plus", name: "多 1 小時", size: 25, enabled: c.canAdjust(minutes: 60)) { timer.adjustCountdown(minutes: 60) }
                    .buttonRepeatBehavior(.enabled)
            }
        }
        Group { if naming { nameForm } else { savedRow } }
            .frame(height: 22)
            .onDisappear { if naming { setNaming(false) } }   // the draft stays; not another form's keyboard
            .onChange(of: geom.isExpanded) { setNaming(false) }   // reopened before it had faded out: this same view comes back
    }

    /// The user's own countdowns: a click starts one.
    private var savedRow: some View {
        HStack(spacing: 6) {
            Button { setNaming(true) } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                    if saved.items.isEmpty { Text("儲存成常用倒數").font(.system(size: 11, weight: .medium)).fixedSize() }
                }
                .foregroundColor(.white.opacity(0.7))
                .padding(.horizontal, 7).frame(height: 22)
                .background(Capsule().fill(Color.white.opacity(0.1))).contentShape(Capsule())
            }
            .buttonStyle(.plain).named("把 \(ScreenRecorder.elapsed(timer.countdown.length)) 儲存成常用倒數")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) { ForEach(saved.items) { chip($0) } }
            }
        }
    }

    private func chip(_ item: SavedCountdowns.Item) -> some View {
        let on = timer.countdown.name == item.name && timer.countdown.length == item.length
        return Button { timer.startCountdown(item.length, name: item.name) } label: {
            HStack(spacing: 4) {
                Text(verbatim: item.name).fontWeight(.semibold)
                Text("\(item.minutes) 分").monospacedDigit().opacity(0.7)
            }
            .font(.system(size: 11)).lineLimit(1).fixedSize()
            .foregroundColor(on ? .black : .white.opacity(0.85))
            .padding(.horizontal, 9).frame(height: 22)
            .background(Capsule().fill(on ? Color.flatAmber : Color.white.opacity(0.1))).contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("點一下開始，按右鍵可以移除")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityAction(named: Text("移除")) { saved.remove(item) }
        .contextMenu { Button("移除") { withAnimation(Motion.standard) { saved.remove(item) } } }
    }

    /// Names the length on the dial, which can still be changed meanwhile.
    private var nameForm: some View {
        let ready = saved.canSave(name: saved.draft, length: timer.countdown.length)
        return HStack(spacing: 8) {
            TextField("名稱，例如：泡茶", text: $saved.draft)
                .textFieldStyle(.plain).font(.system(size: 11.5))
                .padding(.horizontal, 9).frame(height: 22)
                .background(Capsule().fill(Color.white.opacity(0.1)))
                .focused($nameFocused)
                .onSubmit(save)
            Button("取消") { saved.draft = ""; setNaming(false) }.buttonStyle(.plain).font(.system(size: 11)).foregroundColor(.white.opacity(0.6))
            Button(action: save) {
                Text("儲存").font(.system(size: 11, weight: .bold)).foregroundColor(.black)
                    .padding(.horizontal, 9).frame(height: 22)
                    .background(Capsule().fill(Color.flatAmber)).contentShape(Capsule())
            }
            .buttonStyle(.plain).disabled(!ready).opacity(ready ? 1 : 0.4)
        }
    }

    private func setNaming(_ on: Bool) {
        NotchPanel.acceptKeyboard(on, on: geom)
        naming = on
        if on { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { nameFocused = true } }
    }
    private func save() {
        guard saved.save(name: saved.draft, length: timer.countdown.length) else { return }
        timer.renameCountdown(SavedCountdowns.cleanName(saved.draft))   // the play button now starts this one
        saved.draft = ""
        setNaming(false)
    }
}

private struct StopwatchControls: View {
    @ObservedObject var timer: FocusTimer

    var body: some View {
        let s = timer.stopwatch
        HStack(spacing: 10) {
            TimerButton(icon: s.isRunning ? "pause.fill" : "play.fill", name: s.isRunning ? "暫停" : s.isActive ? "繼續" : "開始計時", big: true) {
                if s.isRunning { timer.pauseStopwatch() } else { timer.startStopwatch() }
            }
            TimerButton(icon: "arrow.counterclockwise", name: "歸零", enabled: s.isActive) { timer.resetStopwatch() }
        }
        .frame(maxHeight: .infinity)   // the only row of this side: centred in what is left
    }
}

private struct TimerPill: View {
    let label: String
    let on: Bool
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                .foregroundColor(on ? .black : .white.opacity(0.85))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(on ? tint : Color.white.opacity(0.1)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct TimerButton: View {
    let icon: String
    let name: LocalizedStringKey
    var big = false
    var size: CGFloat = 30
    var enabled = true
    let action: () -> Void

    var body: some View {
        let side = big ? 38 : size
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: big ? 15 : 12, weight: .bold))
                .foregroundColor(big ? .black : .white)
                .frame(width: side, height: side)
                .background(Circle().fill(big ? Color.white : Color.white.opacity(0.12)))
                .contentShape(Circle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .named(name)
        .disabled(!enabled).opacity(enabled ? 1 : 0.35)
    }
}
