import AppKit
import Network

/// Mac state changes shown in the island: network up/down, displays plugged in or out, Low Power Mode, overheating and
/// keyboard input source. Public, permission-free sources only (other apps' notifications cannot be read without
/// Full Disk Access, so they are not mirrored).
final class SystemEvents {
    static let shared = SystemEvents()

    struct Net: Equatable { let online: Bool; let kind: String }

    private let pathMonitor = NWPathMonitor()
    private var lastNet: Net?
    private var offlineShown = false
    private var drops = 0   // tells a drop's own 3 s wait from an earlier one's
    private var screens: [String] = []
    private var lastThermal = ProcessInfo.processInfo.thermalState

    func start() {
        screens = NSScreen.screens.map(\.localizedName)
        pathMonitor.pathUpdateHandler = { [weak self] p in
            let n = Net(online: p.status == .satisfied, kind: Self.kind(of: p))
            DispatchQueue.main.async { self?.netChanged(n) }
        }
        pathMonitor.start(queue: .global(qos: .utility))

        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensChanged()
        }
        nc.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            guard AppSettings.shared.batteryNotices else { return }
            NoticeCenter.shared.post(Self.lowPowerNotice(ProcessInfo.processInfo.isLowPowerModeEnabled), seconds: 2.5)
        }
        nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.thermalChanged()
        }
    }

    // MARK: Handlers (the first reading after launch is never announced)

    /// A drop must last 3 s before it is shown (Wi-Fi blips, waking from sleep), and "back online" only follows a shown drop.
    func netChanged(_ n: Net) {
        let old = lastNet
        lastNet = n
        guard let note = Self.netNotice(from: old, to: n) else { return }
        drops += 1
        let drop = drops
        if n.online {
            let shown = offlineShown
            offlineShown = false   // also with the notices off: a leftover would hide the next drop
            if shown, AppSettings.shared.systemNotices { NoticeCenter.shared.post(note, seconds: 2.5) }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self = self, self.drops == drop, AppSettings.shared.systemNotices else { return }
                self.offlineShown = true
                NoticeCenter.shared.post(note, seconds: 3)
            }
        }
    }

    private func screensChanged() {
        let now = NSScreen.screens.map(\.localizedName)
        defer { screens = now }
        guard AppSettings.shared.systemNotices, let note = Self.displayNotice(old: screens, new: now) else { return }
        NoticeCenter.shared.post(note, seconds: 2.5)
    }

    private func thermalChanged() {
        let t = ProcessInfo.processInfo.thermalState
        defer { lastThermal = t }
        guard AppSettings.shared.batteryNotices, let note = Self.thermalNotice(from: lastThermal, to: t) else { return }
        NoticeCenter.shared.post(note, seconds: 4)
    }

    // MARK: Pure notice builders

    /// Only going offline and coming back (switching interfaces, VPNs coming and going are not news).
    static func netNotice(from old: Net?, to new: Net) -> IslandNotice? {
        guard let old = old, old.online != new.online else { return nil }
        if !new.online { return IslandNotice(icon: "wifi.slash", tint: .orange, title: String(localized: "網路"), detail: String(localized: "已中斷連線"), trailing: String(localized: "離線")) }
        let icon = new.kind == "Wi-Fi" ? "wifi" : new.kind == String(localized: "有線網路") ? "cable.connector" : "network"
        return IslandNotice(icon: icon, tint: .flatGreen, title: String(localized: "網路"), detail: String(localized: "已連線（\(new.kind)）"), trailing: "✓")
    }

    static func displayNotice(old: [String], new: [String]) -> IslandNotice? {
        // By count first: with two displays of one model macOS renames both ("Name (1)", "Name (2)"), so unplugging one
        // brings a "new" name.
        if new.count >= old.count, let added = new.first(where: { !old.contains($0) }) ?? (new.count > old.count ? new.last : nil) {
            return IslandNotice(icon: "display", tint: .white, title: String(localized: "已連接螢幕"), detail: clip(added), trailing: "\(new.count)")
        }
        if new.count < old.count, let removed = old.first(where: { !new.contains($0) }) ?? old.last {
            return IslandNotice(icon: "display", tint: .white, title: String(localized: "已中斷螢幕"), detail: clip(removed), trailing: "\(new.count)")
        }
        return nil
    }

    static func lowPowerNotice(_ on: Bool) -> IslandNotice {
        IslandNotice(icon: "leaf.fill", tint: on ? .flatYellow : .white, title: String(localized: "低耗電模式"), detail: on ? String(localized: "已開啟") : String(localized: "已關閉"), trailing: on ? String(localized: "開") : String(localized: "關"))
    }

    /// Only when it gets worse into "serious" or "critical" (the Mac is slowing itself down).
    static func thermalNotice(from old: ProcessInfo.ThermalState, to new: ProcessInfo.ThermalState) -> IslandNotice? {
        guard new.rawValue > old.rawValue, new == .serious || new == .critical else { return nil }
        let critical = new == .critical
        return IslandNotice(icon: "thermometer.high", tint: critical ? .red : .orange, title: String(localized: "Mac 溫度偏高"),
                            detail: critical ? String(localized: "已大幅降速，建議關掉吃效能的工作") : String(localized: "系統正在降速散熱"), trailing: critical ? "!!" : "!")
    }

    // MARK: Readers

    private static func kind(of p: NWPath) -> String {
        p.usesInterfaceType(.wifi) ? "Wi-Fi" : p.usesInterfaceType(.wiredEthernet) ? String(localized: "有線網路") : p.usesInterfaceType(.cellular) ? String(localized: "行動網路") : String(localized: "其他網路")
    }

    /// Names come from devices and the system: shown only, on one line.
    private static func clip(_ s: String) -> String { String(s.replacingOccurrences(of: "\n", with: " ").prefix(40)) }
}
