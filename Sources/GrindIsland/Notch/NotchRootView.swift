import SwiftUI
import AppKit
import Combine

public struct NotchRootView: View {
    @EnvironmentObject private var geom: NotchGeometry   // this display's island
    @ObservedObject private var musicTracker = MusicTracker.shared
    @ObservedObject private var lyricService = LyricService.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var presence = IslandPresence.shared
    @ObservedObject private var notices = NoticeCenter.shared
    @ObservedObject private var focus = FocusTimer.shared
    @ObservedObject private var recorder = ScreenRecorder.shared
    @ObservedObject private var calendar = CalendarService.shared

    @State private var selectedTab: Int = NotchGeometry.launchTab
    @State private var hoverOpenTimer: Timer?
    @State private var songBanner = false
    @State private var bannerTimer: Timer?
    @State private var bounce = false
    @Namespace private var tabNS
    /// Direction of the last tab change: the new page slides in from the side of the tab you picked.
    @State private var tabForward = true
    /// The 額度 page's side (0 額度, 1 用量, 2 時段), kept here so a swipe runs through tabs and sides as one row.
    @State private var quotaSide = LaunchArgs.all.contains("--test-hours") ? 2 : LaunchArgs.all.contains("--test-usage") ? 1 : 0
    /// The pages in the order they are shown (the first `leftTabs` left of the notch). ⌥1… follow this order.
    static let tabs: [(id: Int, title: String, icon: String)] = [(0, String(localized: "歌詞"), "music.note"), (2, String(localized: "計時"), "timer"), (6, String(localized: "控制"), "slider.horizontal.3"), (7, String(localized: "額度"), "chart.bar.fill"), (3, String(localized: "行事曆"), "calendar"), (4, String(localized: "暫存"), "tray.full"), (5, String(localized: "系統"), "gauge.with.dots.needle.50percent")]

    public init() {}

    public var body: some View {
        let compactW: CGFloat = noticeKind != 0 ? geom.noticeWidth : geom.compactWidth
        // Nothing playing and nothing needing attention ("idle"): no island content at all. When the pointer comes
        // near the notch only a rim swells out around it (no music view); a click then opens the island.
        let idle = !presence.isActive && !geom.isExpanded
        let peeking = idle && geom.pointerNear
        // On a notched display the idle silhouette sits behind the notch (invisible) and simply grows out of it, so
        // it never fades. Without a notch there is nothing to hide behind, so it fades in and out instead.
        let visible = !idle || peeking || geom.integrated
        // Pointer resting on the collapsed island makes it swell slightly, like it is being "touched".
        let grow = geom.pointerNear && !geom.isExpanded && !idle
        let currentW = geom.isExpanded ? geom.expandedWidth
            : (idle ? geom.idleWidth + (peeking ? NotchGeometry.idleRimWidth : 0) : compactW + (grow ? geom.swellSize.width : 0))
        let currentH = geom.isExpanded ? geom.expandedHeight
            : (idle ? geom.idleHeight + (peeking ? NotchGeometry.idleRimHeight : 0) : geom.compactHeight + (grow ? geom.swellSize.height : 0))
        // Notch: concave shoulders and a modest radius. Capsule (no notch): fully round when collapsed, a rounded card
        // when expanded, so it morphs like the iPhone's Dynamic Island.
        // The fused capsule wraps the notch with a flat top flush with the screen edge; expanded, its lower corners match the notch's.
        let radius: CGFloat = geom.notchStyle ? (geom.isExpanded ? 18 : 11.5)
            : (geom.attached ? (geom.isExpanded ? NotchGeometry.notchCorner : min(28, currentH / 2))
                : (geom.isExpanded ? NotchGeometry.capsuleCorner : min(44, currentH / 2)))

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                IslandOutline(notched: geom.notchStyle, flatTop: false, cornerRadius: radius)
                .fill(Color.black)
                // The hardware notch casts no shadow; the floating capsule gets a soft one.
                .shadow(
                    color: geom.integrated ? .clear : Color.black.opacity(0.35),
                    radius: geom.integrated ? 6 : 8,
                    x: 0,
                    y: geom.integrated ? 1 : 2
                )

                // Content Layer
                ZStack(alignment: .top) {
                    flyingArt(compactW: compactW, grow: grow)   // underneath, so the page's badges stay on top
                    if geom.isExpanded {
                        expandedNotchBody
                            .frame(width: geom.expandedWidth, height: geom.expandedHeight, alignment: .top)
                            .transition(.islandContent(scale: 0.86, blur: 14)
                                .animation(Motion.open.delay(0.04)))
                    } else if !idle {
                        // Wings and lyric row follow the swell, so the cover / bars move outward with the shape.
                        Group {
                            if geom.integrated {
                                compactNotchBar(width: compactW, swell: grow)
                            } else {
                                capsuleBar(width: compactW, swell: grow)
                            }
                        }
                            .frame(width: compactW, height: geom.compactHeight)
                            .transition(.asymmetric(
                                insertion: .islandContent(scale: 0.8, blur: 8).animation(Motion.standard.delay(0.08)),
                                removal: .islandContent(scale: 0.8, blur: 6).animation(.easeIn(duration: 0.22))))
                    }
                }
                .frame(width: currentW, height: currentH, alignment: .top)
                // Music ↔ notice: the wing items swap with a scale-blur crossfade on one spring.
                .animation(Motion.standard, value: noticeKind)
                // A new cover fades over the old one, on the wing and on the open page.
                .animation(Motion.standard, value: musicTracker.currentArtwork.map(ObjectIdentifier.init))
                .clipShape(IslandOutline(notched: geom.notchStyle, flatTop: false, cornerRadius: radius))
            }
            .frame(width: currentW, height: currentH)
            // The tap area is the island as drawn (it swells when the pointer comes near), not the fixed-size
            // content inside it: otherwise the swollen rim was visible but did nothing when clicked.
            .contentShape(Rectangle())
            .onTapGesture { expandFromClick() }
            .padding(.top, geom.insetTop(idle: idle))
            // Idle and the pointer is away: the silhouette fades out (it only exists as the rim around the notch).
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .animation(Motion.close, value: visible)
            .onHover { isHovered in
            if isHovered {
                // Not while recording: the pause / stop buttons on the wings must be reachable without the island opening.
                if !geom.isExpanded && settings.hoverToOpen && !recorder.recording && Date().timeIntervalSince(geom.reshownAt) > 0.5 {
                    hoverOpenTimer?.invalidate()
                    hoverOpenTimer = Timer.commonModeTimer(interval: 0.3, repeats: false) { _ in
                        DispatchQueue.main.async {
                            withAnimation(Motion.open) {
                                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
                                geom.isExpanded = true
                            }
                        }
                    }
                }
            } else {
                hoverOpenTimer?.invalidate()
                hoverOpenTimer = nil
            }
        }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)   // black in light mode too: the shared controls draw for a dark background
        // ONE animation drives every change of the island (open, close, swell, peek, going idle, a notice
        // appearing, the lyric size changing the height...): whatever changes the state or the target size is animated,
        // so no situation can make the island jump. It lives on the ROOT, outside the centering frame above, so the
        // size and the centered position animate together (inside, one edge would jump first).
        .overlay(alignment: .top) {
            // `--draw-notch`: screenshots do not capture the hardware notch, so draw a stand-in to judge how the island joins it.
            if LaunchArgs.all.contains("--draw-notch") && geom.hasNotch {
                UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8)
                    .fill(Color.black)
                    .frame(width: geom.realNotchSize.width, height: geom.realNotchSize.height)
                    .offset(x: geom.realNotchDX)
                    .allowsHitTesting(false)
            }
            // Setting 外觀 › 瀏海白線: a 1pt white line around the real notch.
            if settings.notchOutline && geom.hasNotch {
                UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8)
                    .stroke(Color.white, lineWidth: 1)
                    .frame(width: geom.realNotchSize.width, height: geom.realNotchSize.height)
                    .offset(x: geom.realNotchDX)
                    .allowsHitTesting(false)
            }
        }
        .animation(islandSpring(expanded: geom.isExpanded, idle: idle, nearNotch: geom.pointerNear),
                   value: IslandState(expanded: geom.isExpanded, idle: idle, peeking: peeking, grow: grow,
                                      width: currentW, height: currentH))
        .onChange(of: musicTracker.currentTrack.title) { oldTitle, _ in
            guard !geom.isExpanded, oldTitle != TrackInfo().title else { return }
            songBanner = true
            pop()
            bannerTimer?.invalidate()   // the last song's would take this one's name away early
            bannerTimer = Timer.commonModeTimer(interval: 2.8, repeats: false) { _ in songBanner = false }
        }
        // A notice arriving (or handing over to another feature) gives the collapsed island the same little pop.
        .onChange(of: noticeKind) { _, kind in
            geom.wideBar = kind != 0
            if kind != 0 && !geom.isExpanded { pop() }
        }
        // A page turned off in settings while open: go to the first page still shown.
        .onChange(of: settings.hiddenTabs) { _, hidden in
            if hidden.contains(selectedTab), let first = Self.tabs.first(where: { !hidden.contains($0.id) }) { switchTab(first.id) }
        }
        // onChange skips initial values: a new island (launch, another display) starts on a shown page, and a notice
        // already up gives it the wide bar's hit area.
        .onAppear {
            geom.wideBar = noticeKind != 0
            if settings.hiddenTabs.contains(selectedTab), let first = Self.tabs.first(where: { !settings.hiddenTabs.contains($0.id) }) {
                selectedTab = first.id
            }
        }
        // Two-finger swipe on this open island (posted by NotchPanel): left = next, right = previous, through the
        // tabs shown and the 額度 page's sides in between, round from the last tab to the first.
        .onReceive(NotificationCenter.default.publisher(for: .islandSwipe)) { note in
            guard (note.object as AnyObject?) === geom, let next = note.userInfo?["next"] as? Bool,
                  let to = IslandPaging.target(order: Self.tabs.map(\.id).filter { !settings.hiddenTabs.contains($0) },
                                               tab: selectedTab, side: quotaSide, pagedTab: 7, sides: QuotaPageView.sides, next: next)
            else { return }
            if to.tab == selectedTab {
                withAnimation(QuotaPageView.flip) { quotaSide = to.side }
            } else {
                if to.tab == 7 { quotaSide = to.side }   // the page appears already on the side it is entered from
                switchTab(to.tab, forward: next)
            }
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        .onChange(of: geom.requestedTab) { _, tab in
            guard let tab = tab else { return }
            geom.requestedTab = nil
            if tab != selectedTab { switchTab(tab) }
        }
    }

    // MARK: - Compact Notch Mode
    /// What the collapsed island shows, most important first:
    /// 1. A Mac notice (volume, brightness, charging, AirPods…): it lasts seconds, and what you just adjusted must
    ///    answer at once, so it goes over everything (but while recording only as the text between the wings).
    /// 2. A screen recording, 3. a meeting about to start, 4. music, 5. a timer (focus, countdown, stopwatch).
    private var sysNotice: IslandNotice? { notices.current }
    /// A timer owns the collapsed bar when it runs and no music plays (with music it sits in the right wing).
    private var timerBar: Bool { noticeKind == 3 }
    /// A meeting about to start: over the music only in its last 2 minutes, otherwise when nothing plays.
    private var meeting: CalendarService.Item? {
        guard let m = calendar.upcoming else { return nil }
        return !musicTracker.isPlaying || m.start.timeIntervalSince(calendar.now) <= 120 ? m : nil
    }
    /// What the collapsed island is showing: 0 music, 2 a Mac notice, 3 a timer, 4 a meeting about to start,
    /// 5 a screen recording. Ranked as described at `sysNotice` (a recording right after the Mac notice; the
    /// wings keep its pause and stop buttons all the time).
    private var noticeKind: Int {
        Self.rank(macNotice: notices.current != nil, meeting: meeting != nil,
                  timerAlone: focus.shown != nil && !musicTracker.isPlaying, recording: recorder.recording)
    }

    static func rank(macNotice: Bool, meeting: Bool, timerAlone: Bool, recording: Bool = false) -> Int {
        macNotice ? 2 : recording ? 5 : meeting ? 4 : timerAlone ? 3 : 0
    }

    /// Recording: the left wing pauses / resumes, the right wing stops (both right on the collapsed island).
    private var recordingIcon: some View {
        RecordControl(kind: recorder.paused ? .resume : .pause) { recorder.togglePause() }
            .frame(width: 36, alignment: .center)
    }

    /// While recording a notice has only the text row, so the new song's name does not take it.
    private var showsBanner: Bool { songBanner && !(recorder.recording && sysNotice != nil) }

    private var recordingStop: some View {
        RecordControl(kind: .stop, live: !recorder.paused) { recorder.stop() }
    }

    /// Identity of the compact lyric row: it changes (and so slides) with the lyric line, but not while a notification
    /// is showing, or the notice text would scroll every time the lyric moves on.
    private var lyricRowID: Int {
        showsBanner ? -1 : sysNotice != nil ? -5 : noticeKind == 5 ? -8 : noticeKind == 4 ? -7 : timerBar ? -6 : lyricService.isIntro ? -2 : lyricService.isInterlude ? -4 : lyricService.compactLineIndex
    }

    private func compactNotchBar(width: CGFloat, swell: Bool) -> some View {
        // The island shape grows by +24 wide / +18 tall (measured from the reference app). Instead of re-laying
        // the content out (which does not animate smoothly), the wings and lyric row are driven by the same
        // value: near-critically-damped springs, so everything settles in ~0.25s without bouncing, and the
        // lyric row drops down with the bulge like a hanging drop.
        let wingSpring = Motion.swell(damping: 0.78)
        let rowSpring = Motion.swell(damping: 0.82)
        let wing = (width - geom.notchWidth) / 2
        // While swollen each wing is swell.width/2 wider (its centre moves out by a quarter) and the capsule is
        // swell.height taller (its centre moves down by half): move the content by exactly that so it stays centred.
        let swellX = swell ? geom.swellSize.width / 4 : 0
        let swellY = swell ? geom.swellSize.height / 2 : 0
        // The notch shape's concave shoulders take 6pt off each outer end: centre the wing items on what is drawn.
        let shoulderX: CGFloat = geom.notchStyle ? 3 : 0
        let tint: Color = musicTracker.artworkTint

        return VStack(spacing: 0) {
            // Row 1: wings on both sides of the camera cutout
            HStack(spacing: 0) {
                // A ZStack, not an HStack with spacers: while one item swaps for another both exist for a moment,
                // and side by side they pushed each other off centre. Overlapping, each stays at the wing's centre.
                ZStack {
                    if recorder.recording {
                        recordingIcon.transition(.wingSwap)
                    } else if let sn = sysNotice {
                        noticeIcon(sn).transition(.wingSwap)
                    } else if noticeKind == 4, let m = meeting {
                        meetingIcon(m).transition(.wingSwap)
                    } else if timerBar {
                        timerIcon.transition(.wingSwap)
                    } else if let nsImg = musicTracker.currentArtwork {
                        Image(nsImage: nsImg)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 24, height: 24)
                            .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                            .scaleEffect(swell ? 1.1 : 1)
                            .opacity(artFlies ? 0 : 1)   // drawn by `flyingArt` instead, keeps the layout
                            .transition(.wingSwap)
                    } else {
                        Image(systemName: "music.note")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white.opacity(0.8))
                    }
                }
                .frame(width: wing, height: geom.notchHeight)
                .offset(x: shoulderX - swellX, y: (geom.compactHeight - geom.notchHeight) / 2 + swellY)   // centred on the whole capsule, not just the notch band
                .animation(wingSpring, value: swell)

                Spacer()
                    .frame(width: geom.notchWidth, height: geom.notchHeight)

                ZStack {   // overlapping, like the left wing
                    if recorder.recording {
                        recordingStop.padding(.trailing, 8).transition(.wingSwap)
                    } else if let sn = sysNotice {
                        noticeTrailing(sn).transition(.wingSwap)
                    } else if noticeKind == 4, let m = meeting {
                        meetingTrailing(m).transition(.wingSwap)
                    } else if timerBar {
                        timerTrailing.transition(.wingSwap)
                    } else if focus.shown != nil {
                        timerMini.transition(.wingSwap)   // music plays: the timer shares the right wing
                    } else {
                        MiniAudioVisualizer(isPlaying: musicTracker.isPlaying, tint: tint)
                            .scaleEffect(swell ? 1.12 : 1)
                            .transition(.wingSwap)
                    }
                }
                .frame(width: wing, height: geom.notchHeight)
                // Microphone / camera in use: dots at the wing's outer top corner, clear of what the wing shows.
                .overlay(alignment: .topTrailing) { MediaUseDots().padding(.top, 5).padding(.trailing, 6 + shoulderX) }
                .offset(x: swellX - shoulderX, y: (geom.compactHeight - geom.notchHeight) / 2 + swellY)
                .animation(wingSpring.delay(0.015), value: swell)
            }
            .frame(width: width, height: geom.notchHeight)

            // Row 2: lyric rows, physically below the camera cutout
            do {
                // The old and new line share one ZStack cell, so while both exist they overlap in place. (In a stack
                // they were laid out one above the other, which made the whole row jump up for a frame.)
                ZStack {
                    compactLyricRows(width: width, tint: tint, lineIndex: lyricService.compactLineIndex)
                        .id(lyricRowID)
                        // Old line lifts away while the new one rises in, overlapping, so there is no empty gap.
                        .transition(.asymmetric(
                            insertion: .lyricSlide(y: 10).animation(Motion.lyric),
                            removal: .lyricSlide(y: -10).animation(Motion.lyric)))
                }
                .animation(Motion.lyric, value: lyricRowID)   // the swap needs a transaction, or the transition above never runs and the line hard-cuts
                .frame(width: width, height: geom.compactHeight - geom.notchHeight)
                    .offset(y: swellY > 0 ? swellY - 1 : 0)   // -1: the 1.05 scale below already pushes the text down a little
                    .scaleEffect(swell ? 1.05 : 1, anchor: .top)
                    .animation(rowSpring, value: swell)
            }
        }
        .scaleEffect(bounce ? 1.07 : 1, anchor: .top)
    }

    /// No notch: everything on one line inside a floating capsule, like the iPhone's Dynamic Island:
    /// round cover on the left, the lyric in the middle, the bars on the right.
    private func capsuleBar(width: CGFloat, swell: Bool) -> some View {
        let tint: Color = musicTracker.artworkTint
        let side = noticeKind != 0 ? NotchGeometry.capsuleNoticeSide : NotchGeometry.capsuleSide
        let lyricWidth = width - 2 * side
        return HStack(spacing: 0) {
            ZStack {
                if recorder.recording {
                    recordingIcon.transition(.wingSwap)
                } else if let sn = sysNotice {
                    noticeIcon(sn).transition(.wingSwap)
                } else if noticeKind == 4, let m = meeting {
                    meetingIcon(m).transition(.wingSwap)
                } else if timerBar {
                    timerIcon.transition(.wingSwap)
                } else if let nsImg = musicTracker.currentArtwork {
                    Image(nsImage: nsImg)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 24, height: 24)
                        .clipShape(Circle())
                        .transition(.wingSwap)
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white.opacity(0.8))
                }
            }
            .frame(width: side)

            ZStack {
                // compactLyricRows pads 22pt on each side, so hand it 44pt more than the room it really has.
                compactLyricRows(width: lyricWidth + 44, tint: tint, lineIndex: lyricService.compactLineIndex)
                    .padding(.horizontal, -22)   // the same for texts without a fixed width (notices)
                    .id(lyricRowID)
                    .transition(.asymmetric(
                        insertion: .lyricSlide(y: 10).animation(Motion.lyric),
                        removal: .lyricSlide(y: -10).animation(Motion.lyric)))
            }
                .animation(Motion.lyric, value: lyricRowID)   // the swap needs a transaction, or the transition above never runs and the line hard-cuts
            .frame(width: lyricWidth)
            .clipped()

            ZStack {
                if recorder.recording {
                    recordingStop.transition(.wingSwap)
                } else if let sn = sysNotice {
                    noticeTrailing(sn).transition(.wingSwap)
                } else if noticeKind == 4, let m = meeting {
                    meetingTrailing(m).transition(.wingSwap)
                } else if timerBar {
                    timerTrailing.transition(.wingSwap)
                } else if focus.shown != nil {
                    timerMini.transition(.wingSwap)
                } else {
                    MiniAudioVisualizer(isPlaying: musicTracker.isPlaying, tint: tint).transition(.wingSwap)
                }
            }
            .frame(width: side)
        }
        .frame(width: width, height: geom.compactHeight)
        .scaleEffect(swell ? 1.04 : 1)
        .animation(Motion.swell(damping: 0.8), value: swell)
        .scaleEffect(bounce ? 1.07 : 1)
    }

    private func meetingIcon(_ m: CalendarService.Item) -> some View {
        Image(systemName: "calendar").font(.system(size: 22, weight: .semibold)).foregroundColor(m.color)
            .symbolEffect(.bounce, options: .repeat(2), value: m.id)
    }

    private func meetingTrailing(_ m: CalendarService.Item) -> some View {
        Text(CalendarService.countdown(to: m.start, now: calendar.now, short: true))
            .modifier(WingValue(color: m.color))
            .contentTransition(.numericText(countsDown: true))
    }

    /// `.focus` only while a timer that just ended fades out.
    private var timerFace: FocusTimer.Face { focus.face(focus.shown ?? .focus) }

    private var timerIcon: some View {
        let f = timerFace
        return ZStack {
            FocusRing(progress: f.progress, tint: f.tint, lineWidth: 3.2)
            Image(systemName: f.icon)
                .font(.system(size: 13, weight: .bold)).foregroundColor(f.tint)
        }
        .frame(width: 30, height: 30)
    }

    /// No rolling digits: a roll lasts most of a second, so the app would be drawing for the whole session (5% CPU).
    private var timerTrailing: some View {
        Text(timerFace.time)
            .modifier(WingValue(color: timerFace.tint))
    }

    /// The timer squeezed beside the music: a small ring with its minutes inside.
    private var timerMini: some View {
        let f = timerFace
        return ZStack {
            FocusRing(progress: f.progress, tint: f.tint, lineWidth: 2.2)
            Text(verbatim: f.minutes > 180 ? "\((f.minutes + 30) / 60)h" : "\(f.minutes)")
                .font(.system(size: 9, weight: .bold)).monospacedDigit().foregroundColor(f.tint)
                .lineLimit(1).minimumScaleFactor(0.6).frame(width: 14)   // "180"
        }
        .frame(width: 20, height: 20)
    }

    @ViewBuilder
    private func noticeIcon(_ n: IslandNotice) -> some View {
        if let level = n.battery {
            BatteryGauge(percent: level, charging: n.charging, tint: n.tint)
        } else if let pods = n.earbuds {
            DeviceRing(icon: n.icon, level: pods.buds)
        } else {
            // A level (volume, brightness, keyboard light) fills the symbol's variable parts and bounces on every step.
            Image(systemName: n.icon, variableValue: n.meter).font(.system(size: 24, weight: .semibold)).foregroundColor(n.tint)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce.wholeSymbol, value: n.meter)   // whole symbol: by-layer bounce moved the waves sideways
        }
    }

    @ViewBuilder
    private func noticeTrailing(_ n: IslandNotice) -> some View {
        Group {
            if let level = n.battery {
                BatteryPercentText(percent: level)
            } else if let pods = n.earbuds, let c = pods.caseLevel {
                DeviceRing(icon: pods.caseIcon, level: c, size: 30)
            } else {
                Text(n.trailing).contentTransition(.numericText())   // digits roll when the value changes
            }
        }
        .modifier(WingValue(color: n.tint))
    }

    /// The island swells a little and springs back.
    private func pop() {
        guard !Motion.isReduced() else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.45)) { bounce = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { bounce = false }
        }
    }

    private let tabSpacing: CGFloat = 5
    private static let leftTabs = 4

    private func tabButtons(_ list: ArraySlice<(id: Int, title: String, icon: String)>) -> some View {
        ForEach(list, id: \.id) { t in
            TabButton(title: t.title, icon: t.icon, isSelected: selectedTab == t.id, namespace: tabNS,
                      badgeCount: nil) {
                // A tap opens 額度 on its first side, as before; only a swipe from the right enters on the last one.
                if t.id == 7 && t.id != selectedTab { quotaSide = 0 }
                switchTab(t.id)
            }
        }
    }

    /// `forward`: the slide direction when the caller knows it (a swipe wrapping from the last tab to the first still
    /// moves forward); otherwise it follows the bar.
    private func switchTab(_ id: Int, forward: Bool? = nil) {
        guard id != selectedTab else { return }
        // Display order, not ids (控制 6 sits before 額度 7, 行事曆 3 after it): the page slides the way the bar reads.
        let at = { (tab: Int) in Self.tabs.firstIndex(where: { $0.id == tab }) ?? 0 }
        tabForward = forward ?? (at(id) > at(selectedTab))
        DispatchQueue.main.async {   // after `tabForward` is rendered, so the old page leaves in the right direction
            withAnimation(Motion.standard) { selectedTab = id }
        }
    }

    private func wingButton(_ icon: String, _ color: Color, _ label: String, _ action: @escaping () -> Void) -> some View {
        // A tap gesture, not a Button: a Button's click also reached the island's own tap and expanded it;
        // a child's tap gesture wins over the parent's, so the click stays here.
        let tap = {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            action()
        }
        return Image(systemName: icon)
            .font(.system(size: 10.5, weight: .heavy))
            .foregroundColor(.white)
            .frame(width: 22, height: 22)
            .background(Circle().fill(color))
            .contentShape(Circle())
            .onTapGesture(perform: tap)
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(label)
            .accessibilityAction { tap() }
    }

    /// The cover is one view on top of both layouts, so opening grows the wing cover into the page's artwork (and
    /// closing shrinks it back) on the island's own spring, instead of one image fading out while another fades in.
    private var artFlies: Bool {
        geom.integrated && musicTracker.currentArtwork != nil && (presence.isActive || geom.isExpanded)
            && (geom.isExpanded ? selectedTab == 0 : noticeKind == 0)
    }

    @ViewBuilder
    private func flyingArt(compactW: CGFloat, grow: Bool) -> some View {
        if artFlies, let img = musicTracker.currentArtwork {
            let open = geom.isExpanded
            // Same as the bar's song-change bounce: scaled about the island's top centre, which is this view's origin.
            let k: CGFloat = !open && bounce ? 1.07 : 1
            let side: CGFloat = (open ? 120 : (grow ? 24 * 1.1 : 24)) * k
            // Centres relative to the island's top centre: the left wing's middle (plus the swell shift), or the
            // now-playing page's artwork slot (top bar, 8pt padding, `contentEdge` inset).
            let wing = (compactW - geom.notchWidth) / 2
            let cx = open ? -geom.expandedWidth / 2 + geom.contentEdge + 60
                : -compactW / 2 + wing / 2 + (geom.notchStyle ? 3 : 0) - (grow ? geom.swellSize.width / 4 : 0)   // + shoulder, as in the bar
            let cy = open ? geom.topBarHeight + 8 + 60
                : geom.compactHeight / 2 + (grow ? geom.swellSize.height / 2 : 0)
            ZStack {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill).id(ObjectIdentifier(img)).transition(.opacity)
            }
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: open ? 18 : 6.5 * side / 24, style: .continuous))
                .offset(x: cx * k, y: cy * k - side / 2)
                .allowsHitTesting(false)
                .transition(.opacity)   // not wingSwap: its scale would pull the offset cover toward the island's centre
        }
    }

    /// Click on the collapsed island: expand it.
    private func expandFromClick() {
        guard !geom.isExpanded else { return }
        withAnimation(Motion.open) {
            // Open on the page of whatever the collapsed island was showing.
            let page: Int? = switch noticeKind {
            case 3: 2
            case 4: 3
            case _ where recorder.recording: 6   // the controls page has the stop button
            default: nil
            }
            if noticeKind == 3, let kind = focus.shown { focus.side = kind }
            if let page, !settings.hiddenTabs.contains(page) { selectedTab = page }
            geom.isExpanded = true
        }
    }

    /// Sweep progress of the line at `index`: lines already sung are fully lit, lines to come are unlit, and only the
    /// current line follows the live progress. A line sliding out therefore keeps its lit state instead of
    /// snapping to dim when the next line becomes current.
    private func sweepProgress(forLine index: Int) -> CGFloat {
        let current = lyricService.compactLineIndex
        if index < current { return 1 }
        if index > current { return 0 }
        return lyricService.liveCompactProgress(forLine: index)
    }

    @ViewBuilder
    private func compactLyricRows(width: CGFloat, tint: Color, lineIndex: Int) -> some View {
        VStack(alignment: .center, spacing: 1) {
            if showsBanner {
                Text("\(musicTracker.currentTrack.title)  ·  \(musicTracker.currentTrack.artist)")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(tint)
                    .lineLimit(1)
            } else if let sn = sysNotice {
                if let level = sn.meter {
                    HStack(spacing: 6) {
                        if recorder.recording {   // no room on the wings: say here what the bar measures
                            Image(systemName: sn.icon, variableValue: level).font(.system(size: 11, weight: .semibold)).foregroundColor(sn.tint)
                        }
                        MeterBar(value: level)
                    }
                    .padding(.top, recorder.recording ? 0 : 4)   // the icon is taller than the bar
                } else {
                    HStack(spacing: 5) {
                        Text("\(sn.title):").font(.system(size: 11.5, weight: .bold)).foregroundColor(sn.tint)
                            .lineLimit(1).fixedSize()
                        // Too long for the row: it scrolls, so what to do about it (which setting…) can be read.
                        // The charge is on the right wing, which a recording needs for its stop button.
                        let detail = recorder.recording && sn.charging ? "\(sn.detail) \(sn.trailing)" : sn.detail
                        ViewThatFits(in: .horizontal) {
                            Text(detail).font(.system(size: 11.5, weight: .medium)).foregroundColor(.white).lineLimit(1)
                            if sn.isPreview {
                                Text(detail).font(.system(size: 11.5, weight: .medium)).foregroundColor(.white).lineLimit(1)
                            } else {
                                FlowingKaraokeView(text: detail, progress: 1, fontSize: 11.5, weight: .medium)
                            }
                        }
                    }
                }
            } else if noticeKind == 5 {
                HStack(spacing: 5) {
                    Text(recorder.paused ? "已暫停:" : "錄影中:").font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(recorder.paused ? .orange : .red)
                    Text(ScreenRecorder.elapsed(recorder.elapsed))
                        .font(.system(size: 11.5, weight: .semibold)).monospacedDigit().foregroundColor(.white)
                        .contentTransition(.numericText())
                }
            } else if noticeKind == 4, let m = meeting {
                HStack(spacing: 5) {
                    Text("會議:").font(.system(size: 11.5, weight: .bold)).foregroundColor(m.color)
                    Text(m.title).font(.system(size: 11.5, weight: .medium)).foregroundColor(.white).lineLimit(1)
                }
            } else if timerBar, focus.shown != .focus {
                HStack(spacing: 0) {
                    Text(timerFace.status)
                    if focus.shown == .countdown { Text(verbatim: ": ") + Text(verbatim: focus.countdown.name.isEmpty ? ScreenRecorder.elapsed(focus.countdown.length) : focus.countdown.name).foregroundColor(.white) }
                }
                .lineLimit(1)
                .font(.system(size: 11.5, weight: .bold)).foregroundColor(timerFace.tint)
            } else if timerBar {
                let c = focus.clock
                HStack(spacing: 5) {
                    Text(c.phase == .focus ? (c.isRunning ? "專注中:" : "已暫停:") : "休息中:")
                        .font(.system(size: 11.5, weight: .bold)).foregroundColor(focus.tint)
                    Text(c.phase == .focus ? "第 \(c.cycles + 1) 輪・\(c.preset.focus) 分鐘" : "休息 \(c.preset.rest) 分鐘")
                        .font(.system(size: 11.5, weight: .medium)).foregroundColor(.white).lineLimit(1)
                }
            } else if lyricService.isInterlude {
                InterludeDots(tint: tint, paused: !musicTracker.isPlaying, progress: { lyricService.liveInterludeProgress() })
            } else if lyricService.isIntro, lyricService.compactLyrics?.lines.isEmpty == false {
                // Intro: no lyric yet, so just the song title.
                Text(musicTracker.currentTrack.title)
                    .font(.system(size: 13 * CGFloat(settings.lyricFontScale), weight: .semibold))
                    .foregroundColor(tint)
                    .lineLimit(1)
            } else if let doc = lyricService.compactLyrics, !doc.lines.isEmpty {
                let idx = min(max(lineIndex, 0), doc.lines.count - 1)
                let line = doc.lines[idx]
                let progress = sweepProgress(forLine: idx)
                // Paused, nothing moves: no frames. A seek or another offset then redraws through `compactLineProgress`.
                let live: (() -> CGFloat)? = musicTracker.isPlaying ? { [lyricService] in lyricService.liveCompactProgress(forLine: idx) } : nil

                let so = CGFloat(settings.lyricFontScale)

                if settings.showTranslation, settings.translationSideBySide, let tr = line.translation {
                    // Left / right: original and translation each get half the row around a fixed divider;
                    // whichever half is too long scrolls as a marquee inside its own half.
                    let half = (width - 44 - 13 - 20) / 2   // 20 narrower than the full row: keeps the two centred texts a little closer together
                    HStack(spacing: 0) {
                        FlowingKaraokeView(
                            text: line.text, progress: progress, progressProvider: live,
                            fontSize: 13 * so, highlight: tint, weight: .semibold, centered: true, paused: live == nil
                        )
                        .frame(width: half)
                        Color.clear.frame(width: 13)   // gap between the two halves (no divider line)
                        FlowingKaraokeView(
                            text: tr, progress: progress, progressProvider: live,
                            fontSize: 13 * so, highlight: tint.opacity(0.75), weight: .semibold, centered: true, paused: live == nil
                        )
                        .frame(width: half)
                    }
                    .frame(width: width - 44)
                } else {
                    FlowingKaraokeView(
                        text: line.text,
                        translation: nil,
                        progress: progress, progressProvider: live,
                        fontSize: 13 * so,
                        highlight: tint,
                        weight: .semibold,
                        centered: true, paused: live == nil
                    )
                    .frame(width: width - 44)

                    if settings.showTranslation, let tr = line.translation {
                        // Same marquee as the lyric when the translation is wider than the row.
                        FlowingKaraokeView(
                            text: tr, progress: progress, progressProvider: live,
                            fontSize: 13 * so, highlight: tint.opacity(0.7), weight: .semibold, centered: true, paused: live == nil
                        )
                        .frame(width: width - 44)
                    }
                }
            } else if !musicTracker.hasTrack {
                Text("尚未播放音樂")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.55))
            } else {
                Text("\(musicTracker.currentTrack.title)  ·  \(musicTracker.currentTrack.artist)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 22)   // keep text clear of the rounded bottom corners
        .frame(maxHeight: .infinity, alignment: .center)
        .allowsHitTesting(false)   // text scrolled out of sight still took the clicks for the button it was over
    }

    // MARK: - Expanded Notch Mode (510x205)
    private var expandedNotchBody: some View {
        VStack(spacing: 0) {
            // Top Bar: Tab Switcher (Left), Cutout Space (Center), Tool Controls (Right)
            HStack(spacing: 0) {
                // Tabs are split around the camera (4 left, the rest right) so none ever sits under the notch.
                HStack(spacing: tabSpacing) { tabButtons(Self.tabs.prefix(Self.leftTabs).filter { !settings.hiddenTabs.contains($0.id) }[...]) }
                .padding(.leading, geom.contentEdge)

                Spacer()

                // Camera gap: only the notch layout has the hardware in the way of the top bar.
                if geom.integrated {
                    Spacer().frame(width: geom.notchWidth, height: geom.notchHeight)
                    Spacer()
                }

                // Top-Right: the remaining tabs, then [ ⚙ ] (the 譯 toggle is on the music page)
                HStack(spacing: 4) {   // tight: the first tab must clear the notch
                    HStack(spacing: tabSpacing) { tabButtons(Self.tabs.dropFirst(Self.leftTabs).filter { !settings.hiddenTabs.contains($0.id) }[...]) }
                    // Settings: opens the settings window and tucks the island away.
                    Button(action: { geom.collapseAndShowSettings() }) {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white.opacity(0.55))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .named("設定")
                }
                .padding(.trailing, geom.contentEdge - 5)   // the gear glyph sits 5pt inside its 22pt tap area: align the glyph, not the box
            }
            .frame(height: geom.topBarHeight)

            // Content area fills everything below the notch, so the top bar never moves between tabs.
            ZStack {
                Group {
                    switch selectedTab {
                    case 0: NowPlayingView(hideArtwork: artFlies)
                    case 2: TimerPage()
                    case 3: CalendarPageView()
                    case 4: ShelfPage()
                    case 5: SystemPageView()
                    case 7: QuotaPageView(mode: $quotaSide)
                    default: ControlsView()
                    }
                }
                .id(selectedTab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.asymmetric(insertion: .tabSlide(x: tabForward ? 36 : -36),
                                        removal: .tabSlide(x: tabForward ? -36 : 36)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Tab Switcher Button
private struct TabButton: View {
    let title: String
    let icon: String
    let isSelected: Bool
    var width: CGFloat = 34
    let namespace: Namespace.ID
    var badgeCount: Int? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .symbolEffect(.bounce, value: isSelected)
                .frame(width: width, height: 26)
                .foregroundColor(isSelected ? .white : .white.opacity(0.55))
                .background {
                    // One highlight that slides between the tabs.
                    if isSelected {
                        RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.14))
                            .matchedGeometryEffect(id: "tabPill", in: namespace)
                    }
                }
                // A transparent background is not clickable in SwiftUI: without this, an unselected tab only reacted
                // when the click landed exactly on the icon's strokes.
                .contentShape(Rectangle())
                .overlay(alignment: .topTrailing) {
                    if let count = badgeCount, count > 0 {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 7, height: 7)
                            .offset(x: -3, y: 3)
                    }
                }
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Mini Audio Visualizer
/// Core Animation moves the bars in the window server: drawn by SwiftUI, they kept the app busy as long as music played.
private struct MiniAudioVisualizer: View {
    let isPlaying: Bool
    let tint: Color

    var body: some View {
        AudioBars(isPlaying: isPlaying, tint: NSColor(tint)).frame(width: 18, height: 16).accessibilityHidden(true)
    }
}

private struct AudioBars: NSViewRepresentable {
    let isPlaying: Bool
    let tint: NSColor
    func makeNSView(context: Context) -> AudioBarsView { AudioBarsView() }
    func updateNSView(_ v: AudioBarsView, context: Context) { v.show(playing: isPlaying, tint: tint) }
}

final class AudioBarsView: NSView {
    private(set) var bars: [CALayer] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for i in 0..<4 {
            let bar = CALayer()
            bar.cornerRadius = 1.3
            bar.bounds = CGRect(x: 0, y: 0, width: 2.6, height: 4)
            bar.position = CGPoint(x: 1.35 + 5.1 * CGFloat(i), y: 8)
            layer?.addSublayer(bar)
            bars.append(bar)
        }
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Paused, or with Reduce Motion on: the bars settle flat and nothing runs.
    func show(playing: Bool, tint: NSColor) {
        for (i, bar) in bars.enumerated() {
            bar.backgroundColor = tint.cgColor
            bar.opacity = playing ? 0.9 : 0.45
            let moving = playing && !Motion.isReduced()
            guard moving != (bar.animation(forKey: "wave") != nil) else { continue }
            if moving {
                let wave = CABasicAnimation(keyPath: "bounds.size.height")
                wave.fromValue = 5
                wave.toValue = 14
                wave.duration = .pi / (3.1 + Double(i) * 0.9)
                wave.timeOffset = Double(i) * 0.55   // the bars start apart
                wave.autoreverses = true
                wave.repeatCount = .infinity
                wave.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                wave.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
                wave.isRemovedOnCompletion = false   // stays while the display sleeps
                bar.add(wave, forKey: "wave")
            } else {
                let settle = CABasicAnimation(keyPath: "bounds.size.height")
                settle.fromValue = bar.presentation()?.bounds.height
                settle.duration = 0.25
                bar.removeAnimation(forKey: "wave")
                bar.add(settle, forKey: "settle")
            }
        }
    }
}

// MARK: - Island content transition
/// Scales (anchored at the top), fades and blurs content in/out so the island content morphs with the shape.
private struct IslandContentEffect: ViewModifier {
    let scale: CGFloat
    let blur: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .scaleEffect(Motion.scale(scale), anchor: .top)
            .blur(radius: Motion.distance(blur))
            .opacity(opacity)
    }
}

/// Instrumental break: three dots that light up one after another over the break.
private struct InterludeDots: View {
    let tint: Color
    let paused: Bool
    let progress: () -> CGFloat

    var body: some View {
        FrameTimeline(fps: 5, paused: paused) { _ in   // a dot takes seconds to fill
            let p = progress()
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { i in
                    let lit = min(max(p * 3 - CGFloat(i), 0), 1)   // dot i fills during its third of the break
                    Circle()
                        .fill(tint.opacity(0.3 + 0.7 * lit))
                        .frame(width: 6, height: 6)
                }
            }
        }
    }
}

private extension AnyTransition {
    /// A wing item handing over to the other feature's (cover ↔ cat, bars ↔ badge): the old item clears out almost at
    /// once (blurring), the new one blooms in a beat later, once the island has started to reshape (as the best
    /// notch apps do: never two contents on top of each other).
    static var wingSwap: AnyTransition {
        .asymmetric(insertion: .islandContent(scale: 0.6, blur: 10).animation(Motion.standard.delay(0.1)),
                    removal: .islandContent(scale: 0.8, blur: 8).animation(.easeIn(duration: 0.09)))
    }

    static func islandContent(scale: CGFloat, blur: CGFloat) -> AnyTransition {
        .modifier(
            active: IslandContentEffect(scale: scale, blur: blur, opacity: 0),
            identity: IslandContentEffect(scale: 1, blur: 0, opacity: 1)
        )
    }
}

private struct TabSlideEffect: ViewModifier {
    let x: CGFloat
    let opacity: Double
    let blur: CGFloat
    func body(content: Content) -> some View { content.offset(x: Motion.distance(x)).opacity(opacity).blur(radius: Motion.distance(blur)) }
}

// MARK: - Lyric line transition
/// Moves vertically while fading, so a new lyric line rises into place and the old one lifts away.
private struct LyricSlideEffect: ViewModifier {
    let y: CGFloat
    let opacity: Double
    func body(content: Content) -> some View { content.offset(y: Motion.distance(y)).opacity(opacity) }
}

private extension AnyTransition {
    /// A page sliding sideways (with a little blur) as you change tabs.
    static func tabSlide(x: CGFloat) -> AnyTransition {
        .modifier(active: TabSlideEffect(x: x, opacity: 0, blur: 6), identity: TabSlideEffect(x: 0, opacity: 1, blur: 0))
    }

    static func lyricSlide(y: CGFloat) -> AnyTransition {
        .modifier(active: LyricSlideEffect(y: y, opacity: 0), identity: LyricSlideEffect(y: 0, opacity: 1))
    }
}

// MARK: - Island animation
/// Everything that determines how the island looks: when any of it changes, the island animates.
private struct IslandState: Equatable {
    var expanded: Bool
    var idle: Bool
    var peeking: Bool
    var grow: Bool
    var width: CGFloat
    var height: CGFloat
}

/// The spring for the current situation: opening has a little overshoot, tucking into the notch is smooth and
/// unhurried (no bounce), swelling toward the pointer is quick.
private func islandSpring(expanded: Bool, idle: Bool, nearNotch: Bool) -> Animation {
    if expanded { return Motion.open }
    if Motion.isReduced() { return Motion.close }
    if idle { return .spring(response: 0.5, dampingFraction: 0.9) }
    if nearNotch { return .spring(response: 0.3, dampingFraction: 0.8) }
    return Motion.close
}

// MARK: - Island outline
/// The island's silhouette: the notch shape (concave shoulders) on a notched display, a capsule / rounded card on a
/// display without one. The corner radius animates, so a capsule morphs smoothly into the expanded card.
struct IslandOutline: Shape {
    var notched: Bool
    /// Flat top flush with the screen edge, only the lower corners rounded (the fused capsule).
    var flatTop = false
    var cornerRadius: CGFloat

    var animatableData: CGFloat {
        get { cornerRadius }
        set { cornerRadius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        if notched { return NotchShape(cornerRadius: cornerRadius, earRadius: 6).path(in: rect) }
        let r = min(cornerRadius, rect.height / 2)
        if flatTop { return UnevenRoundedRectangle(bottomLeadingRadius: r, bottomTrailingRadius: r, style: .continuous).path(in: rect) }
        return RoundedRectangle(cornerRadius: r, style: .continuous).path(in: rect)
    }
}


/// The value on the collapsed right wing ("24:58", "85%", "Offline"): one text size for all of them, small enough that
/// the usual ones keep clear of the island's edge. Only a longer one shrinks.
private struct WingValue: ViewModifier {
    let color: Color
    func body(content: Content) -> some View {
        content.font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundColor(color)
            .lineLimit(1).minimumScaleFactor(0.55).padding(.horizontal, 6)   // "Offline" just fits the capsule
    }
}

/// The recording buttons on the collapsed wings. Stop looks like a camera's record key (red ring, red square inside;
/// the ring dims while paused); pause is quiet, and once paused turns orange like the "已暫停" text.
private struct RecordControl: View {
    enum Kind { case pause, resume, stop }
    let kind: Kind
    var live = false
    let action: () -> Void

    var body: some View {
        // A tap gesture, not a Button (see `wingButton`): the click must not reach the island's own tap and expand it.
        let tap = {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            action()
        }
        return face
            .frame(width: 24, height: 24)
            .contentShape(Circle())
            .onTapGesture(perform: tap)
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(kind == .stop ? "停止錄影" : kind == .pause ? "暫停錄影" : "繼續錄影")
            .accessibilityAction { tap() }
            .help(kind == .stop ? "停止錄影（⌃⌥R）" : kind == .pause ? "暫停（⌃⌥P）" : "繼續錄影（⌃⌥P）")
    }

    @ViewBuilder private var face: some View {
        switch kind {
        case .stop:
            ZStack {
                Circle().strokeBorder(Color.red.opacity(live ? 1 : 0.5), lineWidth: 2.2)
                RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(Color.red).frame(width: 9, height: 9)
            }
        case .pause:
            ZStack {
                Circle().fill(Color.white.opacity(0.16))
                Image(systemName: "pause.fill").font(.system(size: 10, weight: .heavy)).foregroundColor(.white)
            }
        case .resume:
            ZStack {
                Circle().strokeBorder(Color.orange, lineWidth: 2.2)
                Image(systemName: "play.fill").font(.system(size: 9.5, weight: .heavy)).foregroundColor(.orange).offset(x: 1)
            }
        }
    }
}
