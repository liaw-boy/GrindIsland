import AppKit
import SwiftUI

/// Screen recording from the island (設定 › 功能 › 螢幕錄影): ScreenCaptureKit (`ScreenCapture`) records the display
/// under the pointer, with the Mac's own sound and optionally the microphone (macOS's own recorder cannot take the
/// Mac's sound). The collapsed island shows the time and a stop button, so nothing needs the menu bar.
/// The movie goes to the screenshot folder (and so shows up on the screenshot shelf).
final class ScreenRecorder: ObservableObject {
    static let shared = ScreenRecorder()

    @Published private(set) var started: Date?
    @Published private(set) var now = Date()
    @Published private(set) var paused = false
    var recording: Bool { started != nil }
    /// Recording or still starting one (a file may already be open).
    var busy: Bool { capture != nil }
    var starting: Bool { busy && !recording }
    private var pausedTotal: TimeInterval = 0
    private var pausedSince: Date?

    /// Recorded time so far, without the pauses.
    var elapsed: TimeInterval {
        guard let s = started else { return 0 }
        return (pausedSince ?? now).timeIntervalSince(s) - pausedTotal
    }

    @Published private var capture: ScreenCapture?
    private var ticker: Timer?
    private var file: URL?
    private var stopAsked = false
    private let makeCapture: () -> ScreenCapture

    /// The setting may have been turned off meanwhile: ⌃⌥R / ⌃⌥P were kept only for this recording.
    private let releaseKeys: () -> Void

    /// The arguments are for tests.
    init(makeCapture: @escaping () -> ScreenCapture = { ScreenCapture() },
         releaseKeys: @escaping () -> Void = { if !AppSettings.shared.screenRecording { HotKeys.shared.applyTools(AppSettings.shared.toolHotkeys) } }) {
        self.makeCapture = makeCapture
        self.releaseKeys = releaseKeys
    }

    /// A second press while it is still starting stops it too.
    func toggle() { busy ? stop() : start() }

    func togglePause() {
        guard recording, let c = capture else { return }
        if let since = pausedSince { pausedTotal += Date().timeIntervalSince(since); pausedSince = nil } else { pausedSince = Date() }
        now = Date()
        paused = pausedSince != nil
        c.setPaused(paused)
    }

    /// `folder` is for tests (`--test-record=`); normally the screenshot folder.
    func start(into folder: URL? = nil) {
        guard capture == nil, AppSettings.shared.screenRecording else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen = screen,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return }
        let out = Self.unused((folder ?? ScreenshotShelf.folder).appendingPathComponent(Self.fileName(at: Date())))
        let c = makeCapture()
        capture = c
        stopAsked = false
        file = out
        let options = ScreenCapture.Options(systemAudio: AppSettings.shared.recordSystemAudio,
                                            microphone: AppSettings.shared.recordMicrophone)
        c.start(displayID: id, scale: screen.backingScaleFactor, to: out, options: options, ready: { [weak self] ok in
            guard let self = self, self.capture === c else { return }
            guard ok else {
                self.capture = nil; self.file = nil
                self.releaseKeys()
                Self.cannotRecord(writable: FileManager.default.isWritableFile(atPath: out.deletingLastPathComponent().path))
                return
            }
            guard !self.stopAsked else { return }   // cancelled just as it began: `ended` follows
            self.started = Date()
            self.now = Date()
            self.ticker = Timer.commonModeTimer(interval: 1, repeats: true, tolerance: Timer.clockTolerance) { [weak self] _ in self?.now = Date() }
        }, ended: { [weak self] outcome in self?.finished(outcome) })
    }

    /// `.screen`: the whole display under the pointer at once. `.pick`: macOS's own crosshair, drag an area or press
    /// Space and click a window. Both go to the screenshot folder.
    enum ShotKind { case screen, pick }

    /// The arguments for `screencapture` (pure, for tests): `display` counts from 1 like screencapture does.
    static func screenshotArguments(_ kind: ShotKind, display: Int, file: String) -> [String] {
        switch kind {
        case .screen: return ["-D", String(display), file]
        case .pick: return ["-i", file]   // interactive: drag an area, or Space for a window; Esc cancels
        }
    }

    func screenshot(_ kind: ShotKind = .pick) {
        let mouse = NSEvent.mouseLocation
        let display = (NSScreen.screens.firstIndex { $0.frame.contains(mouse) } ?? 0) + 1
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let out = Self.unused(ScreenshotShelf.folder.appendingPathComponent(String(localized: "截圖 \(f.string(from: Date())).png")))
        // The island closes first, so it is not in the way of the selection.
        withAnimation(Motion.close) { NotchGeometry.all.allObjects.forEach { $0.isExpanded = false } }
        // Whole screen: wait for the island to finish closing, so it is in the picture as it normally looks.
        DispatchQueue.main.asyncAfter(deadline: .now() + (kind == .screen ? 0.5 : 0.35)) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = Self.screenshotArguments(kind, display: display, file: out.path)
            try? p.run()
        }
    }

    /// Stops and writes the movie (the notice follows once the file is closed).
    func stop() { stopAsked = true; capture?.stop() }

    /// Stops and waits (blocking) until the file is closed: only for quitting.
    func stopAndWait(seconds: Double) {
        guard let c = capture else { return }
        stopAsked = true
        let closed = DispatchSemaphore(value: 0)
        c.stop { closed.signal() }
        _ = closed.wait(timeout: .now() + seconds)
    }

    private func finished(_ outcome: ScreenCapture.Outcome) {
        ticker?.invalidate(); ticker = nil
        capture = nil
        let wasRecording = started != nil
        started = nil
        paused = false; pausedSince = nil; pausedTotal = 0
        if outcome == .saved {
            NoticeCenter.shared.post(IslandNotice(icon: "record.circle", tint: .white, title: String(localized: "錄影已儲存"),
                                                  detail: file?.lastPathComponent ?? "", trailing: "✓"), seconds: 3)
        } else if outcome == .partial {
            NoticeCenter.shared.post(IslandNotice(icon: "exclamationmark.triangle.fill", tint: .orange, title: String(localized: "錄影中斷"),
                                                  detail: String(localized: "中斷前的部分已儲存（磁碟空間不足？）"), trailing: "!"), seconds: 5)
        } else if !wasRecording && stopAsked {   // stopped before it had begun: nothing was lost
            NoticeCenter.shared.post(IslandNotice(icon: "record.circle", tint: .white, title: String(localized: "錄影已取消"),
                                                  detail: "", trailing: ""), seconds: 2)
        } else {
            // The writer failed on the way (disk full, display gone): the user must not think it was saved.
            NoticeCenter.shared.post(IslandNotice(icon: "exclamationmark.triangle.fill", tint: .orange, title: String(localized: "錄影未儲存"),
                                                  detail: String(localized: "寫入影片時發生錯誤（磁碟空間不足？）"), trailing: "!"), seconds: 5)
        }
        file = nil
        releaseKeys()
    }

    /// Could not start: the folder cannot be written to, else most likely no Screen Recording permission yet.
    private static func cannotRecord(writable: Bool) {
        NoticeCenter.shared.post(IslandNotice(icon: "exclamationmark.triangle.fill", tint: .orange, title: String(localized: "無法錄影"),
                                              detail: writable ? String(localized: "到「系統設定 › 隱私權與安全性 › 螢幕與系統錄音」允許 GrindIsland")
                                                                     : String(localized: "無法寫入截圖資料夾"), trailing: "!"), seconds: 5)
    }

    /// "螢幕錄影 2026-11-02 21.05.33.mov", like macOS names its own recordings.
    static func fileName(at date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return String(localized: "螢幕錄影 \(f.string(from: date)).mov")
    }

    /// `url` if free, else "name 2.ext", "name 3.ext"…: two shots in the same second must not overwrite each other.
    static func unused(_ url: URL, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> URL {
        let base = url.deletingPathExtension(), ext = url.pathExtension
        var candidate = url, n = 2
        while exists(candidate.path) {
            candidate = URL(fileURLWithPath: base.path + " \(n)").appendingPathExtension(ext)
            n += 1
        }
        return candidate
    }

    /// "1:05" / "12:30" / "1:02:03".
    static func elapsed(_ s: TimeInterval) -> String {
        let t = max(0, Int(s))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}
