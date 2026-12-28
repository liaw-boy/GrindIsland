import Combine
import CoreAudio
import AppKit
import SwiftUI

public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var panelSync: AnyCancellable?
    private var screenSync: NSObjectProtocol?
    private var notchPanel: NotchPanel?

    /// Quitting (or a Sparkle update restarting the app) mid-recording: block until the movie is written, at most 5 s
    /// (closing the file is asynchronous; quitting at once leaves an unplayable .mov). Not .terminateLater: a reply
    /// queued on the main queue never runs when terminate itself was called from a main-queue block.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if ScreenRecorder.shared.busy { ScreenRecorder.shared.stopAndWait(seconds: 5) }
        return .terminateNow
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        Updater.shared.start()   // before the menu, which shows "檢查更新…" only when updates are available
        // 1. Setup Status Bar Menu Item
        setupStatusBarItem()

        // Drop cached lyrics of songs that were not played for a while.
        LyricCache.shared.purgeExpired(days: LyricCache.retentionDays)
        TextGrabber.removeLeftovers()
        LimitedDownload.forgetOldRequests()

        // 2. Start Core Background Trackers
        // `--simulate-idle` never starts the music tracker, to check the "nothing playing" state.
        if !LaunchArgs.all.contains("--simulate-idle") { MusicTracker.shared.start() }
        BatteryMonitor.shared.start()
        VolumeMonitor.shared.start()
        BrightnessMonitor.shared.start()
        MediaKeys.shared.apply(enabled: AppSettings.shared.takeOverMediaKeys)
        ClipboardHistory.shared.apply(enabled: AppSettings.shared.clipboardHistory)
        HotKeys.shared.apply(AppSettings.shared.islandHotkey)
        HotKeys.shared.applyTools(AppSettings.shared.toolHotkeys)
        ScreenshotShelf.shared.apply(enabled: AppSettings.shared.screenshotShelf)
        // `--test-clipboard` (with the setting on) fills the history with made-up text, for screenshots.
        if LaunchArgs.all.contains("--test-clipboard") {
            for t in ["https://example.com/docs/getting-started", "let total = items.reduce(0, +)", "Meeting moved to 3 pm"] {
                ClipboardHistory.shared.add(t)
            }
        }
        SystemEvents.shared.start()
        MediaUse.shared.apply(enabled: AppSettings.shared.mediaUseNotices)
        ClaudeQuota.shared.start()
        AIUsage.shared.start()
        // `--test-volume-at=N` shows the volume indicator stepping 40% → 70% N seconds after launch (no real change).
        if let arg = LaunchArgs.all.first(where: { $0.hasPrefix("--test-volume-at=") }),
           let seconds = Double(arg.dropFirst("--test-volume-at=".count)) {
            for (i, v) in [0.4, 0.5, 0.6, 0.7].enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds + Double(i) * 0.25) {
                    NoticeCenter.shared.post(VolumeMonitor.notice(volume: Float(v), muted: false), seconds: 1.6)
                }
            }
        }
        // `--test-headphones-at=N` shows the "headphones connected" notice N seconds after launch, with the battery of
        // earbuds connected right now if any (made-up levels otherwise; no reconnect needed).
        if let arg = LaunchArgs.all.first(where: { $0.hasPrefix("--test-headphones-at=") }),
           let seconds = Double(arg.dropFirst("--test-headphones-at=".count)) {
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                let real = LaunchArgs.all.contains("--test-fake-battery") ? nil : VolumeMonitor.bluetoothReport().flatMap { VolumeMonitor.budBattery(json: $0, name: "") }
                let b = real ?? .init(left: 98, right: 97, case_: 84, main: nil)
                NoticeCenter.shared.post(VolumeMonitor.deviceNotice(name: "AirPods Pro", transport: kAudioDeviceTransportTypeBluetooth, battery: b), seconds: 6)
            }
        }
        // `--test-brightness-at=N` shows the display, then the keyboard brightness indicator (no real change).
        if let arg = LaunchArgs.all.first(where: { $0.hasPrefix("--test-brightness-at=") }),
           let seconds = Double(arg.dropFirst("--test-brightness-at=".count)) {
            for (i, v) in [0.5, 0.56, 0.62].enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds + Double(i) * 0.25) {
                    NoticeCenter.shared.post(BrightnessMonitor.notice(level: Float(v), keyboard: false), seconds: 1.6)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 3) {
                NoticeCenter.shared.post(BrightnessMonitor.notice(level: 0.75, keyboard: true), seconds: 1.6)
            }
        }
        // `--test-shelf=<folder>` puts that folder's files on the shelf (only for the bare executable's own settings).
        if let arg = LaunchArgs.all.first(where: { $0.hasPrefix("--test-shelf=") }) {
            let dir = URL(fileURLWithPath: String(arg.dropFirst("--test-shelf=".count)))
            ShelfStore.shared.add((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
        }
        // `--test-record=<folder>` records 3 s into that folder (not the Desktop), to check the island while recording.
        if let arg = LaunchArgs.all.first(where: { $0.hasPrefix("--test-record=") }) {
            let dir = URL(fileURLWithPath: String(arg.dropFirst("--test-record=".count)), isDirectory: true)
            // With `--test-record-pause`: paused from 2.5 s to 4 s and stopped at 5.5 s (the movie should be ~1.5 s shorter).
            let pause = LaunchArgs.all.contains("--test-record-pause")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { ScreenRecorder.shared.start(into: dir) }
            if pause {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { ScreenRecorder.shared.togglePause() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { ScreenRecorder.shared.togglePause() }
            }
            // With `--test-record-quit`: quits at 3 s instead of stopping (the movie must still be complete).
            // `--test-record-quit-early`: quits while the recording is still starting (no broken file may be left).
            let early = LaunchArgs.all.contains("--test-record-quit-early")
            if early || LaunchArgs.all.contains("--test-record-quit") {
                DispatchQueue.main.asyncAfter(deadline: .now() + (early ? 1.05 : 3)) { NSApp.terminate(nil) }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + (pause ? 5.5 : 4)) { ScreenRecorder.shared.stop() }
            }
        }
        CalendarService.shared.start()   // only if access was granted before; never asks at launch
        // `--test-timer` starts a 25/5 focus timer at launch (to check its displays without clicking).
        if LaunchArgs.all.contains("--test-timer") { FocusTimer.shared.start(FocusClock.presets[0]) }
        // `--test-countdown=<seconds>` and `--test-stopwatch` start those and open the 計時 page on their side.
        if let arg = LaunchArgs.all.first(where: { $0.hasPrefix("--test-countdown=") }),
           let seconds = Double(arg.dropFirst("--test-countdown=".count)), seconds > 0 {
            FocusTimer.shared.side = .countdown
            FocusTimer.shared.startCountdown(seconds)
        }
        if LaunchArgs.all.contains("--test-stopwatch") {
            FocusTimer.shared.side = .stopwatch
            FocusTimer.shared.startStopwatch()
        }
        // `--test-month=2027-01` opens the mini calendar on that month (to check a six-week month's layout).
        if let arg = LaunchArgs.all.first(where: { $0.hasPrefix("--test-month=") }) {
            let p = arg.dropFirst("--test-month=".count).split(separator: "-").compactMap { Int($0) }
            if p.count == 2, let m = Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: 1)) {
                CalendarService.shared.shownMonth = m
            }
        }
        // `--test-charge-at=N` shows the "charger connected" notice N seconds after launch (no real plug needed).
        if let arg = LaunchArgs.all.first(where: { $0.hasPrefix("--test-charge-at=") }),
           let seconds = Double(arg.dropFirst("--test-charge-at=".count)) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                let p = BatteryMonitor.read()?.percent ?? 80
                if let n = BatteryMonitor.notice(from: .init(percent: p, onAC: false), to: .init(percent: p, onAC: true)) {
                    NoticeCenter.shared.post(n)
                }
            }
        }
        // 3. Display Native Dynamic Island Panel
        self.notchPanel = NotchPanel.shared
        self.notchPanel?.applyVisibility()
        // "所有螢幕": one more island per other display, following the setting and displays coming and going.
        NotchPanel.syncExtraPanels()
        panelSync = AppSettings.shared.objectWillChange.receive(on: DispatchQueue.main)
            .sink { _ in DispatchQueue.main.async { NotchPanel.syncExtraPanels() } }
        screenSync = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                            object: nil, queue: .main) { _ in
            DispatchQueue.main.async { NotchPanel.syncExtraPanels() }
        }

        // `--open-at-launch` expands the island without the pointer on it (to check the auto-collapse).
        if LaunchArgs.all.contains("--open-at-launch") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                withAnimation(Motion.open) { NotchGeometry.shared.isExpanded = true }
            }
        }

        // `--test-menu` opens our own status bar menu at 2s and closes it at 7s (to check that lyrics keep running
        // while a menu is open) without anybody clicking.
        if LaunchArgs.all.contains("--test-menu") {
            Timer.commonModeTimer(interval: 2.0, repeats: false) { [weak self] _ in
                Timer.commonModeTimer(interval: 5.0, repeats: false) { [weak self] _ in self?.statusItem?.menu?.cancelTracking() }
                self?.statusItem?.button?.performClick(nil)
            }
        }

        // `--test-gear` runs the gear button's action 3 seconds after launch (to check it without a click).
        if LaunchArgs.all.contains("--test-gear") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { NotchGeometry.shared.collapseAndShowSettings() }
        }

        // `--settings` opens the settings window at launch (used for visual verification).
        if LaunchArgs.all.contains("--settings") {
            SettingsWindowController.shared.show()
        }
    }

    /// Never shown (the app has no menu bar), but ⌘C, ⌘V, ⌘Z… in a text field and ⌘W in the settings window only work
    /// through a main menu.
    static func mainMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let main = NSMenu()
        main.addItem(NSMenuItem())   // the first one is always the app's own
        for menu in [edit, window] { main.setSubmenu(menu, for: main.addItem(withTitle: menu.title, action: nil, keyEquivalent: "")) }
        return main
    }

    private func setupStatusBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem?.button else { return }
        NSApp.mainMenu = Self.mainMenu()

        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        button.image = NSImage(systemSymbolName: "music.note.house.fill", accessibilityDescription: "GrindIsland")?.withSymbolConfiguration(config)

        let menu = NSMenu()
        
        let titleItem = NSMenuItem(title: "GrindIsland", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        menu.addItem(NSMenuItem.separator())

        let toggleItem = NSMenuItem(title: String(localized: "展開 / 摺疊動態島"), action: #selector(toggleNotch), keyEquivalent: "d")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let settingsItem = NSMenuItem(title: String(localized: "設定…"), action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        if Updater.shared.available {
            let updateItem = NSMenuItem(title: String(localized: "檢查更新…"), action: #selector(checkUpdates), keyEquivalent: "")
            updateItem.target = self
            menu.addItem(updateItem)
        }

        let refreshMusicItem = NSMenuItem(title: String(localized: "重新抓取目前歌曲與歌詞"), action: #selector(refreshMusic), keyEquivalent: "r")
        refreshMusicItem.target = self
        menu.addItem(refreshMusicItem)

        let recordItem = NSMenuItem(title: String(localized: "螢幕錄影：開始／停止"), action: #selector(toggleRecording), keyEquivalent: "")
        recordItem.target = self
        menu.addItem(recordItem)


        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: String(localized: "結束 GrindIsland"), action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
    }

    @objc private func checkUpdates() { Updater.shared.checkNow() }
    @objc private func toggleRecording() { ScreenRecorder.shared.toggle() }

    @objc private func toggleNotch() {
        DispatchQueue.main.async {
            withAnimation(Motion.open) {
                NotchGeometry.shared.isExpanded.toggle()
            }
        }
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.show()
    }

    @objc private func refreshMusic() {
        MusicTracker.shared.poll()
        let t = MusicTracker.shared
        if t.hasTrack { LyricService.shared.refetch(title: t.currentTrack.title, artist: t.currentTrack.artist, duration: t.currentTrack.duration) }
    }

    /// Screen recording turned off in settings: its menu item is greyed out (unless one is running, to stop it).
    @objc public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(toggleRecording) || AppSettings.shared.screenRecording || ScreenRecorder.shared.busy
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
