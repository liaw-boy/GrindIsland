import AppKit
import SwiftUI
import Combine

public final class NotchHostingView<Content: View>: NSHostingView<Content> {
    /// The island this view draws (its own display's sizes).
    var geom: NotchGeometry = .shared

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return true
    }

    // The panel never becomes key, so AppKit does not manage the cursor over it, and the window underneath kept
    // showing its own (a resize arrow at its edge). Over the island itself the cursor is the plain arrow; over the
    // transparent margin the window underneath keeps its cursor.
    private var cursorArea: NSTrackingArea?

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = cursorArea { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(a)
        cursorArea = a
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        if hitTest(convert(event.locationInWindow, from: nil)) != nil { NSCursor.arrow.set() }
    }

    public override func cursorUpdate(with event: NSEvent) {
        if hitTest(convert(event.locationInWindow, from: nil)) != nil { NSCursor.arrow.set() } else { super.cursorUpdate(with: event) }
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        let idle = !IslandPresence.shared.isActive && !geom.isExpanded
        // A hidden island must not swallow clicks meant for the menu bar (unless its rim is showing).
        if idle && !geom.pointerNear { return nil }
        // Hit area = the island without its hover swell: the swell is only a cue, and grows over what is just below
        // (e.g. a browser tab's close button), so clicks there must still reach it.
        let compactW = geom.wideBar ? geom.noticeWidth : geom.compactWidth
        let currentW = geom.isExpanded ? geom.expandedWidth
            : (idle ? geom.idleWidth + NotchGeometry.idleRimWidth : compactW)
        let currentH = geom.isExpanded ? geom.expandedHeight
            : (idle ? geom.idleHeight + NotchGeometry.idleRimHeight : geom.compactHeight)

        let activeX = (bounds.width - currentW) / 2
        let activeY = bounds.height - currentH - geom.insetTop(idle: idle) // AppKit coordinates: bottom is 0, top is bounds.height
        let activeRect = CGRect(x: activeX, y: activeY, width: currentW, height: currentH)

        if activeRect.contains(point) {
            return super.hitTest(point)
        }
        return nil
    }
}

public final class NotchPanel: NSPanel {
    /// The main island; `syncExtraPanels()` adds one per other display when "顯示在" is "所有螢幕".
    public static let shared = NotchPanel(geometry: .shared)
    let geom: NotchGeometry

    private var globalMoveMonitor: Any?
    private var localMoveMonitor: Any?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var scrollMonitor: Any?
    private var swipe = SwipeSkip()

    init(geometry: NotchGeometry) {
        self.geom = geometry
        let geom = geometry
        let screen = geometry.screen

        // Window is larger than the expanded island so the spring can overshoot without being clipped.
        let maxW = geom.expandedWidth + Self.overshootW
        let maxH = geom.maxExpandedHeight + Self.overshootH + NotchGeometry.windowExtraTop
        let x = screen.frame.midX - (maxW / 2)
        let y = screen.frame.maxY - maxH
        let rect = NSRect(x: x, y: y, width: maxW, height: maxH)

        super.init(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.isFloatingPanel = true
        self.becomesKeyOnlyIfNeeded = false
        self.level = NSWindow.Level(rawValue: 28) // above other notch apps (e.g. Dynamic Lyrics 2 uses 27)
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        self.backgroundColor = .clear
        self.isOpaque = false
        self.hasShadow = false
        self.isMovable = false
        self.hidesOnDeactivate = false
        self.animationBehavior = .none   // `acceptsKeyboard` takes it off the screen for an instant: no system fade

        _ = CursorAccess.allowInBackground
        let host = NotchHostingView(rootView: NotchRootView().environmentObject(geom))
        host.geom = geom
        // The window has a fixed size: without this the hosting view recomputed its min/max size and constraints on
        // every animation frame, which was most of the island's CPU while lyrics played.
        host.sizingOptions = []
        self.contentView = host

        setupEventMonitors()

        // Re-apply screen / visibility when a preference changes, and watch for fullscreen apps.
        settingsObserver = AppSettings.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.applyPlacement()
                    self?.applyVisibility()
                }
            }
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Let NotchGeometry re-measure first, then move the window to the (possibly different) target screen.
            DispatchQueue.main.async { self?.applyPlacement(); self?.applyVisibility() }
        }
        // A fullscreen app hides the menu bar, so the island steps aside too.
        // macOS says when the Space or the front app changes (looked at again once its animation is over); the slow
        // timer is for an app that covers the screen without either.
        let workspace = NSWorkspace.shared.notificationCenter
        spaceObserver = workspace.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .merge(with: workspace.publisher(for: NSWorkspace.didActivateApplicationNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.applyVisibility()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    if self?.fullscreenTimer != nil { self?.applyVisibility() }   // nil: this island was removed meanwhile
                }
            }
        fullscreenTimer = Timer.commonModeTimer(interval: 5, repeats: true) { [weak self] _ in
            self?.applyVisibility()
        }
        // While expanded, watch the pointer; once it has stayed away for a few seconds the island collapses.
        expansionObserver = geom.$isExpanded
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] expanded in
                self?.watchPointer(whileExpanded: expanded)
                if !expanded {
                    if self?.acceptsKeyboard == true { self?.acceptsKeyboard = false }   // now, not when its form has faded out
                    NoticeCenter.shared.islandClosed()
                }
            }
    }

    private var expansionObserver: AnyCancellable?
    private var collapseTimer: Timer?
    private var outsideSince: Date?
    /// Seconds the pointer may stay outside the expanded island before it collapses: short once the pointer has
    /// been on the island (it collapses as you leave), longer if it never was (opened from the menu, say).
    /// nil: no countdown, because the pointer is on the island, a menu is open or the add-event form is being filled in.
    /// Once another app has taken the keyboard from the form (⌘-Tab), it counts down even under the pointer: the open
    /// island would keep Esc and ⌥1–7 from that app. The typed text is safe in `EventDraft` / `SavedCountdowns.draft`. A form that has not got
    /// the keyboard yet has lost nothing.
    static func collapseDelay(menuOpen: Bool, formOpen: Bool, hasKeyboard: Bool, hadKeyboard: Bool,
                              pointerInside: Bool, pointerEntered: Bool) -> TimeInterval? {
        if menuOpen || (formOpen && hasKeyboard) { return nil }
        if pointerInside && !(formOpen && hadKeyboard) { return nil }
        return pointerEntered ? 0.35 : 2.5
    }
    private var hadKeyboard = false   // since the form opened
    public override func becomeKey() { super.becomeKey(); hadKeyboard = true }
    private var pointerEntered = false
    /// A menu opened from the island (Taildrop targets, a file's context menu) sits outside it: while it is open the
    /// pointer is on the menu, not "gone", so the island stays.
    private var menuOpen = false
    private var menuObservers: [NSObjectProtocol] = []

    private func watchPointer(whileExpanded expanded: Bool) {
        DispatchQueue.main.async { HotKeys.shared.updateOpenKeys() }   // after the new value is set (this runs on willSet)
        collapseTimer?.invalidate()
        collapseTimer = nil
        outsideSince = nil
        pointerEntered = false
        // `--expanded` (used for screenshots) keeps the island open.
        guard expanded, !LaunchArgs.all.contains("--expanded") else { return }
        collapseTimer = Timer.commonModeTimer(interval: 0.1, repeats: true) { [weak self] _ in
            self?.checkAutoCollapse()
        }
    }

    private func checkAutoCollapse() {
        let screen = geom.screen
        let slack: CGFloat = 4
        let island = CGRect(x: screen.frame.midX - geom.expandedWidth / 2 - slack,
                            y: screen.frame.maxY - geom.topInset - geom.expandedHeight - slack,
                            width: geom.expandedWidth + 2 * slack, height: geom.expandedHeight + 2 * slack)
        let inside = island.contains(NSEvent.mouseLocation)
        if inside { pointerEntered = true }
        guard let delay = Self.collapseDelay(menuOpen: menuOpen, formOpen: acceptsKeyboard, hasKeyboard: isKeyWindow, hadKeyboard: hadKeyboard,
                                             pointerInside: inside, pointerEntered: pointerEntered) else {
            outsideSince = nil
            return
        }

        let since = outsideSince ?? Date()
        outsideSince = since
        if Date().timeIntervalSince(since) >= delay {
            outsideSince = nil
            withAnimation(Motion.close) { geom.isExpanded = false }
        }
    }

    static let overshootW: CGFloat = 48
    static let overshootH: CGFloat = 24

    private var settingsObserver: AnyCancellable?
    private var fullscreenTimer: Timer?
    private var spaceObserver: AnyCancellable?
    private var screenChangeObserver: NSObjectProtocol?

    /// Keeps the window centered at the top of the chosen display.
    func applyPlacement() {
        let screen = geom.screen
        let w = geom.expandedWidth + Self.overshootW
        let h = geom.maxExpandedHeight + Self.overshootH + NotchGeometry.windowExtraTop
        let rect = NSRect(x: screen.frame.midX - w / 2, y: screen.frame.maxY - h, width: w, height: h)
        if rect != frame { setFrame(rect, display: false) }
    }

    func applyVisibility() {
        let settings = AppSettings.shared
        let hide = Self.fullscreenAppActive(on: geom.screen)
        if hide {
            if isVisible { orderOut(nil) }
        } else if !isVisible {
            orderFrontRegardless()
        }
    }

    /// True when another app has a normal-layer window covering the whole display (a fullscreen Space).
    private static func fullscreenAppActive(on screen: NSScreen) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let primary = NSScreen.screens.first else { return false }
        let target = CGRect(x: screen.frame.minX, y: primary.frame.maxY - screen.frame.maxY,
                            width: screen.frame.width, height: screen.frame.height)
        let me = ProcessInfo.processInfo.processIdentifier
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != me,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict) else { continue }
            if abs(bounds.minX - target.minX) < 2, abs(bounds.minY - target.minY) < 2,
               abs(bounds.width - target.width) < 2, abs(bounds.height - target.height) < 2 {
                return true
            }
        }
        return false
    }

    /// Pointer proximity: true when the pointer is on, or within ~20pt of, the island (works even when the
    /// pointer is outside our click-through area, so the island can react as you approach the notch).
    private func updatePointerProximity() {
        let m = CGFloat(AppSettings.shared.edgeSensitivity)
        if !IslandPresence.shared.isActive && !geom.isExpanded {
            // Hidden: a rim swells out around the notch when the pointer comes close to it.
            let screen = geom.screen
            let nw = geom.idleWidth
            let side = NotchGeometry.idleRimWidth / 2 + m
            let below = geom.insetTop(idle: true) + geom.notchHeight + NotchGeometry.idleRimHeight + m
            let zone = CGRect(x: screen.frame.midX - nw / 2 - side, y: screen.frame.maxY - below,
                              width: nw + 2 * side, height: below + 4)
            let near = zone.contains(NSEvent.mouseLocation)
            if near != geom.pointerNear { geom.pointerNear = near }
            return
        }
        let screen = geom.screen
        let compactW = geom.wideBar ? geom.noticeWidth : geom.compactWidth
        let w = geom.isExpanded ? geom.expandedWidth : compactW
        let h = geom.isExpanded ? geom.expandedHeight : geom.compactHeight
        // Collapsed: no margin below the island, so reaching for a browser tab just under it does not swell it.
        let below = geom.isExpanded ? m : 0
        let rect = CGRect(x: screen.frame.midX - w / 2 - m, y: screen.frame.maxY - geom.topInset - h - below,
                          width: w + 2 * m, height: h + geom.topInset + below + 4)   // extends above the screen edge too
        let near = rect.contains(NSEvent.mouseLocation)
        if near != geom.pointerNear { geom.pointerNear = near }
    }

    /// Keyboard input is off (clicking the island never steals typing from other apps), except while a text form
    /// on the island needs it (e.g. a new calendar event).
    public var acceptsKeyboard = false {
        didSet {
            hadKeyboard = false
            // Leaving the screen is what hands the keyboard back; after a bare `resignKey()` the next click took it again.
            if acceptsKeyboard { makeKeyAndOrderFront(nil) } else if isKeyWindow { geom.reshownAt = Date(); orderOut(nil); orderFrontRegardless() }
        }
    }
    public override var canBecomeKey: Bool { acceptsKeyboard }

    private var swipeScrolls = false   // this gesture began on a row that scrolls sideways: it does not turn the page
    /// Whether a row under this window point has more than fits, to the left or right.
    static func scrollsSideways(_ view: NSView, at point: NSPoint) -> Bool {
        guard !view.isHidden else { return false }
        if let s = view as? NSScrollView, s.bounds.contains(s.convert(point, from: nil)),
           let doc = s.documentView, doc.frame.width > s.contentView.bounds.width + 1 { return true }
        return view.subviews.contains { scrollsSideways($0, at: point) }
    }

    /// A form (new event, a countdown's name) needs typing: the island it is on (no other display's) takes the keyboard while it shows.
    static func acceptKeyboard(_ on: Bool, on geom: NotchGeometry) {
        for p in all where p.geom === geom && p.acceptsKeyboard != on { p.acceptsKeyboard = on }
    }

    /// The main island plus one per other display when "顯示在" is "所有螢幕".
    static var all: [NotchPanel] { [shared] + extras.values }
    private static var extras: [CGDirectDisplayID: NotchPanel] = [:]

    /// Adds / removes the extra islands to match the setting and the displays plugged in.
    static func syncExtraPanels() {
        let main = NotchGeometry.displayID(of: shared.geom.screen)
        let wanted: Set<CGDirectDisplayID> = AppSettings.shared.targetScreenName == AppSettings.allScreens
            ? Set(NSScreen.screens.compactMap(NotchGeometry.displayID)).subtracting(main.map { [$0] } ?? []) : []
        for (id, p) in extras where !wanted.contains(id) {
            p.teardown()
            extras[id] = nil
        }
        for id in wanted where extras[id] == nil {
            let p = NotchPanel(geometry: NotchGeometry(screenID: id))
            extras[id] = p
            p.applyVisibility()
        }
    }

    /// An extra island going away: stop its timers, observers and monitors (and release the open-island keys).
    func teardown() {
        orderOut(nil)
        geom.teardown()
        fullscreenTimer?.invalidate(); fullscreenTimer = nil
        collapseTimer?.invalidate(); collapseTimer = nil
        settingsObserver = nil
        spaceObserver = nil
        expansionObserver = nil
        if let o = screenChangeObserver { NotificationCenter.default.removeObserver(o) }
        menuObservers.forEach { NotificationCenter.default.removeObserver($0) }
        menuObservers = []
        for m in [globalMoveMonitor, localMoveMonitor, globalMouseMonitor, localMouseMonitor, scrollMonitor, globalDragMonitor] {
            if let m = m { NSEvent.removeMonitor(m) }
        }
        globalMoveMonitor = nil; localMoveMonitor = nil; globalMouseMonitor = nil
        localMouseMonitor = nil; scrollMonitor = nil; globalDragMonitor = nil
        HotKeys.shared.updateOpenKeys()
    }

    private var globalDragMonitor: Any?
    private var dragBaseline = NSPasteboard(name: .drag).changeCount

    private func watchFileDrag(_ event: NSEvent) {
        let pb = NSPasteboard(name: .drag)
        if event.type == .leftMouseDown { dragBaseline = pb.changeCount; return }
        guard pb.changeCount != dragBaseline, pb.types?.contains(.fileURL) == true,
              !AppSettings.shared.hiddenTabs.contains(Self.shelfTab) else { return }   // shelf turned off in settings
        let screen = geom.screen
        // Near the notch; when the island is open on another page, anywhere over it.
        let h: CGFloat = geom.isExpanded ? geom.topInset + geom.expandedHeight + 4 : 64
        let zone = CGRect(x: screen.frame.midX - geom.expandedWidth / 2, y: screen.frame.maxY - h, width: geom.expandedWidth, height: h)
        guard zone.contains(NSEvent.mouseLocation) else { return }
        dragBaseline = pb.changeCount   // once per drag
        geom.wantsShelfFiles = true
        geom.requestedTab = Self.shelfTab
        if !geom.isExpanded {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            withAnimation(Motion.open) { geom.isExpanded = true }
        }
    }
    static let shelfTab = 4

    private func setupEventMonitors() {
        globalMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            DispatchQueue.main.async { self?.updatePointerProximity() }
        }
        localMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            self?.updatePointerProximity()
            return event
        }

        // Close on outside click
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self = self, self.geom.isExpanded,
                  !LaunchArgs.all.contains("--expanded") else { return }
            let mouseLoc = NSEvent.mouseLocation
            if !self.frame.contains(mouseLoc) {
                DispatchQueue.main.async {
                    withAnimation(Motion.close) {
                        self.geom.isExpanded = false
                    }
                }
            }
        }

        menuObservers = [NSMenu.didBeginTrackingNotification, NSMenu.didEndTrackingNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.menuOpen = name == NSMenu.didBeginTrackingNotification
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            // Only clicks in the island's own window: a click on one of its menus is not "outside".
            guard let self = self, event.window === self, self.geom.isExpanded,
                  !LaunchArgs.all.contains("--expanded") else { return event }
            let windowPoint = event.locationInWindow
            let currentW = self.geom.expandedWidth
            let currentH = self.geom.expandedHeight
            guard let cv = self.contentView else { return event }
            let activeX = (cv.bounds.width - currentW) / 2
            let activeY = cv.bounds.height - currentH - self.geom.insetTop(idle: false)   // same rect as hitTest
            let activeRect = CGRect(x: activeX, y: activeY, width: currentW, height: currentH)

            if !activeRect.contains(windowPoint) {
                DispatchQueue.main.async {
                    withAnimation(Motion.close) {
                        self.geom.isExpanded = false
                    }
                }
            }
            return event
        }

        // A file drag reaching the notch opens the island on the shelf page, so the file can be dropped there.
        // The drag pasteboard keeps old contents, so only a drag that started after the last mouse-down counts.
        globalDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged]) { [weak self] event in
            DispatchQueue.main.async { self?.watchFileDrag(event) }
        }

        // Two-finger horizontal swipe (trackpad gestures only, not wheel mice): on the collapsed island it skips
        // tracks; on the open island it is posted as `.islandSwipe` for paged views (the usage charts).
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
            guard let self = self else { return event }
            if event.phase == .began {
                self.swipe.begin()   // reset even if this gesture is ignored, so no stale travel carries over
                self.swipeScrolls = self.contentView.map { Self.scrollsSideways($0, at: event.locationInWindow) } ?? false
            }
            let expanded = self.geom.isExpanded
            guard event.window === self, event.hasPreciseScrollingDeltas,
                  expanded || MusicTracker.shared.isPlaying else { return event }
            // Natural scrolling reports deltas in the fingers' direction; otherwise they are reversed.
            let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
            switch event.phase {
            case .changed: self.swipe.add(fingerDX: sign * event.scrollingDeltaX, fingerDY: sign * event.scrollingDeltaY)
            case .ended:
                if expanded {
                    if let a = self.swipe.end(), !self.swipeScrolls {
                        NotificationCenter.default.post(name: .islandSwipe, object: self.geom, userInfo: ["next": a == .next])
                    }
                    self.swipe.begin()
                    return event
                }
                switch self.swipe.end() {
                case .next?: MusicTracker.shared.nextTrack()
                case .previous?: MusicTracker.shared.previousTrack()
                case nil: return event
                }
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                self.swipe.begin()
            default: break
            }
            return event
        }
    }

    deinit {
        if let g = globalMoveMonitor { NSEvent.removeMonitor(g) }
        if let l = localMoveMonitor { NSEvent.removeMonitor(l) }
        if let g = globalMouseMonitor { NSEvent.removeMonitor(g) }
        if let l = localMouseMonitor { NSEvent.removeMonitor(l) }
        if let s = scrollMonitor { NSEvent.removeMonitor(s) }
    }
}

extension Notification.Name {
    /// A two-finger swipe on an open island; `object` is that island's `NotchGeometry`, `userInfo["next"]` the direction.
    static let islandSwipe = Notification.Name("GrindIslandSwipe")
}

enum CursorAccess {
    /// macOS only lets the active app set the cursor, and the island never becomes active (it would take the
    /// keyboard from what you are typing in). This connection property, used by window tools, lets a background app
    /// set it too. Not public API: if it is missing, the cursor simply behaves as before.
    static let allowInBackground: Void = {
        typealias Conn = @convention(c) () -> Int32
        typealias SetProp = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        guard let c = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_CGSDefaultConnection"),
              let s = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSSetConnectionProperty") else { return }
        let cid = unsafeBitCast(c, to: Conn.self)()
        _ = unsafeBitCast(s, to: SetProp.self)(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }()
}
