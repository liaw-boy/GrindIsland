import AppKit
import SwiftUI

/// The expanded "控制" page: volume, display brightness and keyboard light sliders, and buttons for a screenshot,
/// a screen recording, mute, turning the display off, locking, keeping the Mac awake and ejecting disks. Levels are read while the page is open.
struct ControlsView: View {
    @ObservedObject private var recorder = ScreenRecorder.shared
    @ObservedObject private var awake = KeepAwake.shared
    @ObservedObject private var settings = AppSettings.shared
    @State private var volume: Double = 0
    @State private var muted = false
    @State private var display: Double?   // nil: no display we can set (a desktop Mac): no slider
    @State private var keyboard: Double?
    @State private var timer: Timer?
    @State private var ejectNote: String?   // the eject result, shown on its button for a moment
    @State private var disks: [URL] = []      // re-read every second with the levels
    @State private var picking: [EjectableDisk]?   // choosing a disk: the picker replaces the buttons

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(spacing: picking == nil ? 12 : 0) {
                level("音量", muted ? "speaker.slash.fill" : "speaker.wave.3.fill", value: $volume) { v in
                    guard let dev = MediaKeys.Audio.defaultOutput() else { return }
                    if muted { _ = MediaKeys.Audio.setMuted(dev, false); muted = false }
                    _ = MediaKeys.Audio.setVolume(dev, Float(v))
                }
                if display != nil {
                    level("螢幕亮度", "sun.max.fill", value: Binding(get: { display ?? 0 }, set: { display = $0 })) { v in
                        _ = BrightnessMonitor.shared.setDisplay(Float(v))
                    }
                }
                if keyboard != nil {
                    level("鍵盤背光", "light.max", value: Binding(get: { keyboard ?? 0 }, set: { keyboard = $0 })) { v in
                        _ = BrightnessMonitor.shared.setKeyboard(Float(v))
                    }
                }
            }
            .frame(maxWidth: .infinity)

            Group {
            if let list = picking {
                DiskPickerView(disks: list, eject: { eject($0) }, close: { setPicking(nil) })
                    .frame(maxHeight: .infinity)   // the page's full height (below the tab bar), not just the buttons' 90pt
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            } else {
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
              GridRow {
                tile("rectangle.inset.filled", String(localized: "全螢幕截圖")) { recorder.screenshot(.screen) }
                tile("camera.viewfinder", String(localized: "選取截圖")) { recorder.screenshot(.pick) }
                tile("text.viewfinder", String(localized: "擷取文字")) { TextGrabber.shared.grab() }
                if settings.screenRecording || recorder.recording {   // turned off in settings: no button that does nothing
                    tile(recorder.recording ? "stop.fill" : "record.circle", recorder.recording
                         ? ScreenRecorder.elapsed(recorder.elapsed) : String(localized: "螢幕錄影（按鈕）", defaultValue: "螢幕錄影"),
                         tint: .red, on: recorder.recording) { recorder.toggle() }
                }
                tile(muted ? "speaker.slash.fill" : "speaker.fill", muted ? String(localized: "已靜音") : String(localized: "靜音"), on: muted) {
                    guard let dev = MediaKeys.Audio.defaultOutput() else { return }
                    if MediaKeys.Audio.setMuted(dev, !muted) { muted.toggle() }
                }
              }
              GridRow {
                tile("moon.zzz.fill", String(localized: "睡眠")) { Self.sleepMac() }
                tile("lock.fill", String(localized: "鎖定螢幕（按鈕）", defaultValue: "鎖定螢幕")) { Self.lockScreen() }
                tile(awake.isOn ? "cup.and.saucer.fill" : "cup.and.saucer", awake.isOn ? String(localized: "喚醒中") : String(localized: "保持喚醒（按鈕）", defaultValue: "保持喚醒"),
                     on: awake.isOn) { awake.toggle() }
                tile("eject.fill", ejectNote ?? String(localized: "退出磁碟（按鈕）", defaultValue: "退出磁碟")) {
                    // Read now, not the list from up to a second ago: a disk plugged in since must not be ejected
                    // unasked. Several disks: choose; exactly one (or none, which says so): eject it at once.
                    let now = Self.ejectableVolumes()
                    disks = now
                    if now.count > 1 { setPicking(EjectableDisk.describe(now)) } else { eject(now) }
                }
              }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
            }
            .frame(width: Self.tileWidth * CGFloat(Self.columns) + 6 * CGFloat(Self.columns - 1))   // only as wide as its buttons: the sliders get the rest
        }
        .padding(.horizontal, 26).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            read(); timer?.invalidate(); timer = Timer.commonModeTimer(interval: 1, repeats: true) { _ in read() }
            // `--test-disk-picker` shows the picker at once (to check it without pressing anything that could eject).
            if LaunchArgs.all.contains("--test-disk-picker") { setPicking(EjectableDisk.describe(Self.ejectableVolumes())) }
        }
        .onDisappear { timer?.invalidate(); timer = nil; picking = nil }
    }

    private func read() {
        if let dev = MediaKeys.Audio.defaultOutput() {
            volume = Double(MediaKeys.Audio.volume(dev) ?? 0)
            muted = MediaKeys.Audio.muted(dev) ?? false
        }
        display = BrightnessMonitor.shared.displayLevel().map(Double.init)
        keyboard = BrightnessMonitor.shared.keyboardLevel().map(Double.init)
        let now = Self.ejectableVolumes()
        if now != disks {
            disks = now
            // A disk pulled out or plugged in while choosing.
            if picking != nil { setPicking(now.count > 1 ? EjectableDisk.describe(now) : nil) }
        }
    }

    /// A slider row: icon, track, percentage. `apply` runs as it moves.
    private func level(_ name: LocalizedStringKey, _ icon: String, value: Binding<Double>, apply: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon, variableValue: value.wrappedValue).font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.85)).frame(width: 22).help(name).accessibilityHidden(true)
            IslandSlider(name: name, value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = $0; apply($0) }), range: 0...1,
                         detents: AppSettings.shared.sliderDetents ? [0, 0.25, 0.5, 0.75, 1] : [])
            Text("\(Int((value.wrappedValue * 100).rounded()))").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                .foregroundColor(.white.opacity(0.6)).frame(width: 28, alignment: .trailing).accessibilityHidden(true)
        }
        .frame(maxHeight: picking == nil ? nil : .infinity)   // beside the disk list (full height), spread like its rows
    }

    private func setPicking(_ list: [EjectableDisk]?) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { picking = list }
    }

    private func eject(_ vols: [URL]) {
        Self.eject(vols) { note in
            ejectNote = note
            disks = Self.ejectableVolumes()
            // The picker follows what is left; one disk or none gives the buttons back (the button ejects the last one).
            if picking != nil { setPicking(disks.count > 1 ? EjectableDisk.describe(disks) : nil) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if ejectNote == note { ejectNote = nil } }
        }
    }

    private func tile(_ icon: String, _ title: String, tint: Color = .white, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { tileLabel(icon, title, tint: tint, on: on) }
        .buttonStyle(.plain)
    }

    private func tileLabel(_ icon: String, _ title: String, tint: Color, on: Bool = false) -> some View {
            let onText: Color = tint == .red ? .white : .black
            return VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(on ? onText : tint)
                    .frame(height: 17)   // symbols differ in height: the names stay on one line
                    .symbolEffect(.pulse, options: .repeating, isActive: on && icon == "stop.fill")
                Text(title).font(.system(size: Self.tileFont, weight: .semibold)).monospacedDigit()
                    .foregroundColor(on ? onText : .white.opacity(0.8)).lineLimit(1)
                    .minimumScaleFactor(0.7).padding(.horizontal, 2)   // for a passing status only: names must fit (LocalizationTests)
            }
            .frame(width: Self.tileWidth, height: 42)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(!on ? Color.white.opacity(0.08) : tint == .red ? .flatRed : .white.opacity(0.9)))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    static let tileWidth: CGFloat = 52
    static let tileFont: CGFloat = 9.5
    static let columns = 5

    /// Locks the screen with the system's own ⌃⌘Q (posting keys needs the Accessibility permission).
    static func lockScreen() {
        guard AXIsProcessTrusted() else {
            NoticeCenter.shared.post(IslandNotice(icon: "lock.fill", tint: .orange, title: String(localized: "鎖定螢幕"),
                                                  detail: String(localized: "需要在「輔助使用」允許 GrindIsland"), trailing: "!"), seconds: 3)
            return
        }
        let q: CGKeyCode = 12
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: q, keyDown: down)
            e?.flags = [.maskControl, .maskCommand]
            e?.post(tap: .cghidEventTap)
        }
    }

    /// External / removable disks, SD cards (also the built-in slot) and mounted disk images.
    static func ejectableVolumes() -> [URL] {
        let keys: [URLResourceKey] = [.volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey, .volumeIsLocalKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [])
            .filter { url in
                guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return false }
                return ejectable(path: url.path, ejectable: v.volumeIsEjectable, removable: v.volumeIsRemovable, isInternal: v.volumeIsInternal,
                                 isLocal: v.volumeIsLocal)
            }
    }

    static func volumeName(_ url: URL) -> String {
        String(((try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName ?? url.lastPathComponent).prefix(30))
    }

    /// Ejects `vols`; a disk in use stays and is named.
    static func eject(_ vols: [URL], result: @escaping (String) -> Void = { _ in }) {
        guard !vols.isEmpty else {
            NoticeCenter.shared.post(IslandNotice(icon: "eject.fill", tint: .white, title: String(localized: "退出磁碟"), detail: String(localized: "沒有外接磁碟"), trailing: "0"), seconds: 2)
            result(String(localized: "無外接磁碟"))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var busy: [String] = []
            for url in vols {
                do { try NSWorkspace.shared.unmountAndEjectDevice(at: url) } catch {
                    // Another partition of the same disk: ejecting the first one already took this one with it.
                    if !FileManager.default.fileExists(atPath: url.path) { continue }
                    busy.append(volumeName(url))
                }
            }
            let done = vols.count - busy.count
            DispatchQueue.main.async {
                NoticeCenter.shared.post(busy.isEmpty
                    ? IslandNotice(icon: "eject.fill", tint: .flatGreen, title: String(localized: "已退出"), detail: String(localized: "\(done) 個磁碟，可以拔除了"), trailing: "✓")
                    : IslandNotice(icon: "exclamationmark.triangle.fill", tint: .orange, title: String(localized: "無法退出"),
                                   detail: String(localized: "\(busy.joined(separator: String(localized: "、"))) 使用中"), trailing: "!"), seconds: 3.5)
                result(busy.isEmpty ? String(localized: "已退出 \(done) 個") : String(localized: "\(busy.count) 個使用中"))
            }
        }
    }

    /// Only disks you could unplug: never the startup disk or other fixed internal volumes. Removable media counts even
    /// when internal: a card in the Mac's built-in SD slot reports itself as internal.
    /// Network shares (SMB, AFP…) also sit in /Volumes and are not internal: they are not disks, so never.
    static func ejectable(path: String, ejectable: Bool?, removable: Bool?, isInternal: Bool?, isLocal: Bool? = true) -> Bool {
        guard path != "/", path.hasPrefix("/Volumes/"), isLocal != false else { return false }
        // Many USB drives report fixed, non-ejectable media; that they are not internal is what Finder goes by too.
        return removable == true || isInternal == false || (ejectable == true && isInternal != true)
    }

    /// The display sleeps now (locking it if a password is required after sleep).
    /// Puts the whole Mac to sleep (lock screen and screen off are the 鎖定螢幕 button; this saves power too).
    static func sleepMac() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["sleepnow"]
        try? p.run()
    }
}
