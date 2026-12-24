import Foundation
import IOKit.pwr_mgt

/// "保持喚醒": stops the display and the Mac from sleeping while on (like `caffeinate -d`). Not saved: every launch
/// starts off, and macOS drops the assertion by itself when the app quits.
final class KeepAwake: ObservableObject {
    static let shared = KeepAwake()
    @Published private(set) var isOn = false
    private var assertion = IOPMAssertionID(0)

    func toggle() { isOn ? stop() : start() }

    private func start() {
        let ok = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                             IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                             String(localized: "GrindIsland 保持喚醒") as CFString, &assertion) == kIOReturnSuccess
        isOn = ok
        NoticeCenter.shared.post(ok
            ? IslandNotice(icon: "cup.and.saucer.fill", tint: .flatYellow, title: String(localized: "保持喚醒"), detail: String(localized: "螢幕與 Mac 不會自動睡眠"), trailing: String(localized: "開"))
            : IslandNotice(icon: "exclamationmark.triangle.fill", tint: .orange, title: String(localized: "保持喚醒"), detail: String(localized: "無法開啟"), trailing: "!"),
            seconds: 2)
    }

    private func stop() {
        IOPMAssertionRelease(assertion)
        isOn = false
        NoticeCenter.shared.post(IslandNotice(icon: "cup.and.saucer", tint: .white, title: String(localized: "保持喚醒"), detail: String(localized: "已關閉，恢復正常睡眠"), trailing: String(localized: "關")),
                                 seconds: 2)
    }
}
