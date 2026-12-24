import AppKit
import CoreAudio
import CoreMediaIO
import SwiftUI

/// Whether some app is using the microphone or a camera (設定 › 提示): a notice when one starts, and small dots on the
/// collapsed island while it lasts (orange microphone, green camera, like macOS's own indicators).
/// Reads only the devices' "running somewhere" flags: no permission, nothing is recorded.
final class MediaUse: ObservableObject {
    static let shared = MediaUse()

    @Published private(set) var micOn = false
    @Published private(set) var cameraOn = false
    private var timer: Timer?
    private var lastOff: [Kind: Date] = [:]
    private var first = true

    enum Kind { case mic, camera }

    /// A cheap poll (two property reads per device); a 2 s delay is fine for a notice. Off: no polling at all.
    func apply(enabled: Bool) {
        guard enabled else { timer?.invalidate(); timer = nil; micOn = false; cameraOn = false; first = true; return }
        guard timer == nil else { return }
        poll()
        timer = Timer.commonModeTimer(interval: 2, repeats: true) { [weak self] _ in self?.poll() }
    }

    private func poll() {
        let mic = Self.anyInputRunning(), cam = Self.anyCameraRunning()
        defer { first = false }
        update(.mic, mic, current: &micOn)
        update(.camera, cam, current: &cameraOn)
    }

    private func update(_ kind: Kind, _ on: Bool, current: inout Bool) {
        guard on != current else { return }
        current = on
        let now = Date()
        if !on { lastOff[kind] = now; return }
        // Not at launch (already in use), and not again right after it stopped (a call app toggling the device).
        guard !first, AppSettings.shared.mediaUseNotices, Self.shouldAnnounce(lastOff: lastOff[kind], now: now) else { return }
        let app = kind == .mic ? Self.inputApps().first : nil
        NoticeCenter.shared.post(Self.notice(kind, app: app), seconds: 3)
    }

    static func shouldAnnounce(lastOff: Date?, now: Date) -> Bool {
        guard let off = lastOff else { return true }
        return now.timeIntervalSince(off) > 10
    }

    static func notice(_ kind: Kind, app: String?) -> IslandNotice {
        let name = app.map { String($0.replacingOccurrences(of: "\n", with: " ").prefix(30)) }
        switch kind {
        case .mic:
            return IslandNotice(icon: "mic.fill", tint: .orange, title: String(localized: "麥克風使用中"), detail: name ?? String(localized: "有 App 開始使用麥克風"), trailing: "●")
        case .camera:
            return IslandNotice(icon: "video.fill", tint: .flatGreen, title: String(localized: "相機使用中"), detail: String(localized: "有 App 開始使用相機"), trailing: "●")
        }
    }

    // MARK: Core Audio

    private static func address(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func objects(_ sel: AudioObjectPropertySelector) -> [AudioObjectID] {
        var a = address(sel)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func uint32(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var a = address(sel, scope)
        guard AudioObjectHasProperty(obj, &a) else { return nil }
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    /// Any device with input streams that some process is running. Aggregate devices are skipped: recording the Mac's
    /// sound makes one whose "input" is a process tap, not a microphone (a real mic inside one still counts by itself).
    static func anyInputRunning() -> Bool {
        objects(kAudioHardwarePropertyDevices).contains { dev in
            guard uint32(dev, kAudioDevicePropertyTransportType) != kAudioDeviceTransportTypeAggregate else { return false }
            var a = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(dev, &a, 0, nil, &size) == noErr, size > 0 else { return false }
            return uint32(dev, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
        }
    }

    /// Names of the apps recording audio input (macOS 14.4+; empty before, then the notice names no app).
    static func inputApps() -> [String] {
        guard #available(macOS 14.4, *) else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        return objects(kAudioHardwarePropertyProcessObjectList).compactMap { obj -> String? in
            guard uint32(obj, kAudioProcessPropertyIsRunningInput) == 1 else { return nil }
            var a = address(kAudioProcessPropertyPID)
            var pid: pid_t = 0
            var size = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &pid) == noErr, pid != me else { return nil }
            return NSRunningApplication(processIdentifier: pid)?.localizedName
        }
    }

    // MARK: Core Media IO

    private static func cmioAddress(_ sel: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(sel),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    static func anyCameraRunning() -> Bool {
        var a = cmioAddress(kCMIOHardwarePropertyDevices)
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return false }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &a, 0, nil, size, &used, &ids) == noErr else { return false }
        return ids.contains { dev in
            var r = cmioAddress(kCMIODevicePropertyDeviceIsRunningSomewhere)
            var on: UInt32 = 0
            var got: UInt32 = 0
            return CMIOObjectGetPropertyData(dev, &r, 0, nil, UInt32(MemoryLayout<UInt32>.size), &got, &on) == noErr && on != 0
        }
    }
}

/// Orange (microphone) and green (camera) dots, shown while either is in use.
struct MediaUseDots: View {
    @ObservedObject private var use = MediaUse.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        HStack(spacing: 3) {
            if settings.mediaUseNotices && use.cameraOn { Circle().fill(Color.flatGreen).frame(width: 5, height: 5) }
            if settings.mediaUseNotices && use.micOn { Circle().fill(Color.orange).frame(width: 5, height: 5) }
        }
        .animation(.easeInOut(duration: 0.2), value: use.micOn)
        .animation(.easeInOut(duration: 0.2), value: use.cameraOn)
        .allowsHitTesting(false)
    }
}
