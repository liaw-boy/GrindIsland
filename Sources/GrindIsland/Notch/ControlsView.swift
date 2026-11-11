import AppKit
import SwiftUI

/// The expanded "控制" page: volume, display brightness and keyboard light sliders, and buttons for a screenshot,
/// a screen recording, mute and turning the display off. Levels are read while the page is open.
struct ControlsView: View {
    @ObservedObject private var recorder = ScreenRecorder.shared
    @State private var volume: Double = 0
    @State private var muted = false
    @State private var display: Double = 0
    @State private var keyboard: Double?
    @State private var timer: Timer?
    @State private var ejectNote: String?   // the eject result, shown on its button for a moment

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(spacing: 12) {
                level(muted ? "speaker.slash.fill" : "speaker.wave.3.fill", value: $volume) { v in
                    guard let dev = MediaKeys.Audio.defaultOutput() else { return }
                    if muted { _ = MediaKeys.Audio.setMuted(dev, false); muted = false }
                    _ = MediaKeys.Audio.setVolume(dev, Float(v))
                }
                level("sun.max.fill", value: $display) { v in _ = BrightnessMonitor.shared.setDisplay(Float(v)) }
                if keyboard != nil {
                    level("light.max", value: Binding(get: { keyboard ?? 0 }, set: { keyboard = $0 })) { v in
                        _ = BrightnessMonitor.shared.setKeyboard(Float(v))
                    }
                }
            }
            .frame(maxWidth: .infinity)

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.tileWidth), spacing: 6), count: 3), spacing: 6) {
                tile("camera.viewfinder", "截圖", tint: .white) { recorder.screenshot() }
                tile(recorder.recording ? "stop.fill" : "record.circle", recorder.recording
                     ? ScreenRecorder.elapsed(recorder.now.timeIntervalSince(recorder.started ?? recorder.now)) : "螢幕錄影",
                     tint: .red, on: recorder.recording) { recorder.toggle() }
                tile(muted ? "speaker.slash.fill" : "speaker.fill", muted ? "已靜音" : "靜音", tint: .orange, on: muted) {
                    guard let dev = MediaKeys.Audio.defaultOutput() else { return }
                    if MediaKeys.Audio.setMuted(dev, !muted) { muted.toggle() }
                }
                tile("moon.zzz.fill", "關閉螢幕", tint: .indigo) { Self.sleepDisplay() }
                tile("lock.fill", "鎖定螢幕", tint: .mint) { Self.lockScreen() }
                tile("eject.fill", ejectNote ?? "退出磁碟", tint: .cyan) {
                    Self.ejectAll { note in
                        ejectNote = note
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if ejectNote == note { ejectNote = nil } }
                    }
                }
            }
            .frame(width: Self.tileWidth * 3 + 12)   // only as wide as its buttons: the sliders get the rest
        }
        .padding(.horizontal, 26).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { read(); timer = Timer.commonModeTimer(interval: 1, repeats: true) { _ in read() } }
        .onDisappear { timer?.invalidate(); timer = nil }
    }

    private func read() {
        if let dev = MediaKeys.Audio.defaultOutput() {
            volume = Double(MediaKeys.Audio.volume(dev) ?? 0)
            muted = MediaKeys.Audio.muted(dev) ?? false
        }
        display = Double(BrightnessMonitor.shared.displayLevel() ?? 0)
        keyboard = BrightnessMonitor.shared.keyboardLevel().map(Double.init)
    }

    /// A slider row: icon, track, percentage. `apply` runs as it moves.
    private func level(_ icon: String, value: Binding<Double>, apply: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon, variableValue: value.wrappedValue).font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.85)).frame(width: 22)
            IslandSlider(value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = $0; apply($0) }), range: 0...1,
                         detents: AppSettings.shared.sliderDetents ? [0, 0.25, 0.5, 0.75, 1] : [])
            Text("\(Int((value.wrappedValue * 100).rounded()))").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                .foregroundColor(.white.opacity(0.6)).frame(width: 28, alignment: .trailing)
        }
    }

    private func tile(_ icon: String, _ title: String, tint: Color, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(on ? .white : tint)
                    .symbolEffect(.pulse, options: .repeating, isActive: on && icon == "stop.fill")
                Text(title).font(.system(size: 9.5, weight: .semibold)).monospacedDigit()
                    .foregroundColor(.white.opacity(on ? 1 : 0.8)).lineLimit(1)
            }
            .frame(width: Self.tileWidth, height: 42)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(on ? tint.opacity(0.85) : Color.white.opacity(0.08)))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    static let tileWidth: CGFloat = 58

    /// Locks the screen with the system's own ⌃⌘Q (posting keys needs the Accessibility permission).
    static func lockScreen() {
        guard AXIsProcessTrusted() else {
            NoticeCenter.shared.post(IslandNotice(icon: "lock.fill", tint: .orange, title: "鎖定螢幕",
                                                  detail: "需要在「輔助使用」允許 GrindIsland", trailing: "!"), seconds: 3)
            return
        }
        let q: CGKeyCode = 12
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: q, keyDown: down)
            e?.flags = [.maskControl, .maskCommand]
            e?.post(tap: .cghidEventTap)
        }
    }

    /// Ejects every external / removable disk (and mounted disk images); a disk in use stays and is named.
    static func ejectAll(result: @escaping (String) -> Void = { _ in }) {
        let keys: [URLResourceKey] = [.volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey, .volumeLocalizedNameKey]
        let vols = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [])
            .filter { url in
                guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return false }
                return ejectable(path: url.path, ejectable: v.volumeIsEjectable, removable: v.volumeIsRemovable, isInternal: v.volumeIsInternal)
            }
        guard !vols.isEmpty else {
            NoticeCenter.shared.post(IslandNotice(icon: "eject.fill", tint: .white, title: "退出磁碟", detail: "沒有外接磁碟", trailing: "0"), seconds: 2)
            result("無外接磁碟")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var busy: [String] = []
            for url in vols {
                do { try NSWorkspace.shared.unmountAndEjectDevice(at: url) } catch {
                    busy.append(String(((try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName ?? url.lastPathComponent).prefix(30)))
                }
            }
            let done = vols.count - busy.count
            DispatchQueue.main.async {
                NoticeCenter.shared.post(busy.isEmpty
                    ? IslandNotice(icon: "eject.fill", tint: .green, title: "已退出", detail: "\(done) 個磁碟，可以拔除了", trailing: "✓")
                    : IslandNotice(icon: "exclamationmark.triangle.fill", tint: .orange, title: "無法退出",
                                   detail: "\(busy.joined(separator: "、")) 使用中", trailing: "\(done)/\(vols.count)"), seconds: 3.5)
                result(busy.isEmpty ? "已退出 \(done) 個" : "\(busy.count) 個使用中")
            }
        }
    }

    /// Only disks you could unplug: never the startup disk or other internal volumes.
    static func ejectable(path: String, ejectable: Bool?, removable: Bool?, isInternal: Bool?) -> Bool {
        guard path != "/", path.hasPrefix("/Volumes/") else { return false }
        return (ejectable == true || removable == true) && isInternal != true
    }

    /// The display sleeps now (locking it if a password is required after sleep).
    static func sleepDisplay() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["displaysleepnow"]
        try? p.run()
    }
}
