import SwiftUI
import AppKit
import ServiceManagement

struct SettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case general = "一般", features = "功能", lyrics = "歌詞", notices = "提示", shelf = "暫存", privacy = "隱私", permissions = "權限", about = "關於"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .general: return "rectangle.topthird.inset.filled"
            case .features: return "square.grid.2x2.fill"
            case .lyrics: return "music.note"
            case .notices: return "bell.badge"
            case .shelf: return "tray.full"
            case .privacy: return "hand.raised.fill"
            case .permissions: return "lock.shield.fill"
            case .about: return "info.circle"
            }
        }
        var tint: Color {
            switch self {
            case .general: return .blue
            case .features: return .indigo
            case .lyrics: return .pink
            case .notices: return .orange
            case .shelf: return .teal
            case .privacy: return .green
            case .permissions: return .cyan
            case .about: return .gray
            }
        }
    }

    @ObservedObject private var s = AppSettings.shared
    @ObservedObject private var shelf = ShelfStore.shared
    @ObservedObject private var countdowns = SavedCountdowns.shared
    // `--settings-page=功能` opens on that page (screenshots).
    @State private var page: Page = LaunchArgs.all.first { $0.hasPrefix("--settings-page=") }
        .flatMap { Page(rawValue: String($0.dropFirst("--settings-page=".count))) } ?? .general
    @State private var cachedCount = LyricCache.shared.count()
    @State private var modelsKnown = VolumeMonitor.knownModels.count
    @State private var confirmReset = false
    @State private var language = AppLanguage.chosen
    @State private var confirmRestart = false
    @State private var autoUpdate = Updater.shared.automaticChecks
    // Read from the system each time the window opens, so a change made in System Settings shows here too.
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var axTrusted = MediaKeys.shared.trusted   // re-read every 2s: permission is granted in another app
    @ObservedObject private var clip = ClipboardHistory.shared
    @ObservedObject private var quota = ClaudeQuota.shared
    @Namespace private var sideNS
    private typealias K = IslandStyleKit

    /// The app icon at the size the header draws it (asking for that size picks the sharp 32/64 px artwork
    /// instead of scaling the 1024 px one down, which left jagged edges).
    static let appIcon: NSImage = {
        let i = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        i.size = NSSize(width: 34, height: 34)
        return i
    }()

    /// "1.0.0 (1)" from the bundle's Info.plist; the bare executable (swift run / tests) has none.
    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let v = info["CFBundleShortVersionString"] as? String else { return String(localized: "開發版") }
        return "\(v) (\(info["CFBundleVersion"] as? String ?? "?"))"
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1)
            ZStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    Text(LocalizedStringKey(page.rawValue)).font(.system(size: 22, weight: .bold))
                    content
                }
                .padding(.horizontal, 24).padding(.top, 34).padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(page)   // the whole scroll view: a new page starts at its top
            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: Motion.distance(6))), removal: .opacity))
            }
            .animation(Motion.standard, value: page)
        }
        .toggleStyle(IslandSwitch())
        .font(.system(size: 13))
        .foregroundColor(.primary)
        .frame(width: 780, height: 600)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    /// Like the island's tab bar: the chosen page on a pill that slides to it.
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Image(nsImage: Self.appIcon).resizable().interpolation(.high).antialiased(true).frame(width: 34, height: 34)
                Text("GrindIsland").font(.system(size: 17, weight: .bold)).lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 12).padding(.top, 38).padding(.bottom, 14)
            ForEach(Page.allCases) { p in
                Button { withAnimation(K.spring) { page = p } } label: {
                HStack(spacing: 10) {
                    Image(systemName: p.icon).font(.system(size: 12, weight: .semibold))
                        .foregroundColor(page == p ? p.tint : K.secondary).frame(width: 18)
                    Text(LocalizedStringKey(p.rawValue)).font(.system(size: 13, weight: page == p ? .semibold : .regular))
                        .foregroundColor(page == p ? .primary : .primary.opacity(0.75))
                    Spacer()
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background {
                    if page == p {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.1))
                            .matchedGeometryEffect(id: "side", in: sideNS)
                    }
                }
                .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(page == p ? .isSelected : [])
            }
            Spacer()
            Text(Self.version).font(.system(size: 10)).foregroundColor(K.secondary).padding(12)
        }
        .padding(.horizontal, 8)
        .frame(width: 196)
        .background(Color.primary.opacity(0.03))
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .general: general
        case .features: features
        case .lyrics: lyrics
        case .notices: notices
        case .shelf: shelfPage
        case .privacy: privacy
        case .permissions: PermissionsPage()
        case .about: about
        }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            // Not allowed (e.g. turned off in System Settings, or the bare executable): let the user decide there.
            SMAppService.openSystemSettingsLoginItems()
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Pages

    private var general: some View {
        VStack(alignment: .leading, spacing: 14) {
            card("外觀") {
                row("樣式") {
                    IslandSegmented(selection: $s.islandStyle, options: IslandStyle.allCases.map { ($0, $0.label) })
                }
                Toggle("顯示瀏海白線", isOn: $s.notchOutline)
                row("顯示在") {
                    IslandMenu(selection: $s.targetScreenName,
                               options: [("", String(localized: "自動（內建螢幕）")), (AppSettings.allScreens, String(localized: "所有螢幕"))]
                                   + NSScreen.screens.map { ($0.localizedName, $0.localizedName) })
                }
            }
            card("語言") {
                row("顯示語言") {
                    IslandMenu(selection: Binding(get: { language }, set: { new in
                        guard new != language else { return }
                        language = new; new.choose(); confirmRestart = true
                    }), options: AppLanguage.allCases.map { ($0, $0.label) })
                }
            }
            .alert("重新啟動以切換語言？", isPresented: $confirmRestart) {
                Button("稍後", role: .cancel) {}
                Button("重新啟動") { Self.relaunch() }
            } message: {
                Text("新的語言會在 GrindIsland 下次啟動時套用。")
            }
            card("快捷鍵") {
                row("開關島") {
                    IslandMenu(selection: $s.islandHotkey, options: HotKeys.choices.map { ($0.id, $0.label) })
                }
                Text("島打開時：⌥1～⌥7 依順序切換分頁、Esc 收起。這幾個鍵只在島打開時使用，平常不會佔用。")
                    .font(.system(size: 11)).foregroundColor(K.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle(isOn: $s.toolHotkeys) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("工具快捷鍵")
                        Text(HotKeys.toolKeys.map(\.label).joined(separator: String(localized: "、")) + String(localized: "。隨時可用，不用先打開島；和其他 App 的快捷鍵衝突時可以關掉。"))
                            .font(.system(size: 11)).foregroundColor(K.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            card("行為") {
                Toggle("沒有播放時自動隱藏", isOn: $s.autoHideWhenIdle)
                Toggle("滑鼠停靠時自動打開", isOn: $s.hoverToOpen)
                HStack {
                    Toggle("登入時開啟", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
                    Spacer()
                    Button("登入項目…") { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(IslandButton())
                }
            }
            hint("展開後的分頁：歌詞、計時、控制、額度、行事曆、暫存、系統。把檔案拖到瀏海會直接打開暫存。")
        }
    }

    /// The expanded pages shown in the island, and optional tools.
    private var features: some View {
        VStack(alignment: .leading, spacing: 14) {
            card("展開後的分頁") {
                ForEach(Self.pages, id: \.id) { p in
                    Toggle(isOn: Binding(
                        get: { !s.hiddenTabs.contains(p.id) },
                        set: { on in
                            var h = s.hiddenTabs
                            if on { h.remove(p.id) } else if Self.pages.count - h.count > 1 { h.insert(p.id) }   // keep one
                            s.hiddenTabs = h
                        })) {
                        HStack(spacing: 8) {
                            Image(systemName: p.icon).frame(width: 18).foregroundColor(K.secondary)
                            Text(p.title)
                        }
                    }
                }
            }
            card("工具") {
                Toggle(isOn: $s.screenRecording) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("螢幕錄影")
                        Text("「控制」分頁與狀態列選單可以開始錄影（錄滑鼠所在的螢幕，不會錄到島）；錄影中島上顯示時間與停止鍵。影片存到截圖位置。第一次需要允許「螢幕與系統錄音」。")
                            .font(.system(size: 11)).foregroundColor(K.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if s.screenRecording {
                    Toggle(isOn: $s.recordSystemAudio) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("錄電腦的聲音")
                            Text("開始錄影時，正在播放的聲音會短暫中斷一下（macOS 開始擷取聲音時的限制），影片裡不會錄到這一下。")
                                .font(.system(size: 11)).foregroundColor(K.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if ScreenCapture.canRecordMicrophone {
                        Toggle("錄麥克風（第一次會詢問麥克風權限）", isOn: $s.recordMicrophone)
                    }
                }
                Toggle(isOn: $s.screenshotShelf) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("截圖暫存區")
                        Text("暫存分頁可切換到「截圖」：點一下複製圖片、可直接拖出去。截圖時島上會提示。只讀取截圖位置，不複製也不移動檔案。")
                            .font(.system(size: 11)).foregroundColor(K.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if s.screenshotShelf {
                    row("顯示最近") {
                        IslandSegmented(selection: $s.screenshotKeepDays, options: [(1, String(localized: "1 天")), (3, String(localized: "3 天")), (7, String(localized: "7 天"))])
                    }
                    row("自動清除") {
                        IslandSegmented(selection: $s.screenshotTrashDays, options: [(0, String(localized: "不清除")), (3, String(localized: "3 天")), (7, String(localized: "7 天")), (30, String(localized: "30 天"))])
                    }
                    Text("自動清除：超過天數都沒打開過的截圖移到垃圾桶（可從垃圾桶復原）。只處理截圖位置裡的截圖，其他檔案不會動。")
                        .font(.system(size: 11)).foregroundColor(K.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Toggle(isOn: $s.clipboardHistory) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("剪貼簿歷史")
                        Text("暫存分頁可切換到「剪貼簿」：最近複製的文字（最多 50 段、每段 5,000 字內），點一下再複製、可釘選。只存在記憶體；密碼管理器標記為機密的內容不會記錄。")
                            .font(.system(size: 11)).foregroundColor(K.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if s.clipboardHistory {
                    row("保留") {
                        IslandSegmented(selection: $s.clipboardKeepHours, options: [(1, String(localized: "1 小時")), (24, String(localized: "1 天")), (168, String(localized: "7 天"))])
                    }
                    Text("超過時間的自動清掉，釘選的保留。")
                        .font(.system(size: 11)).foregroundColor(K.secondary)
                }
                Toggle(isOn: $s.sliderDetents) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("控制頁滑桿吸附檔位")
                        Text("音量與亮度拖到 0、25、50、75、100 附近時自動對齊，軌道上的小點是檔位。要微調時按住 ⌥ 拖曳就不會吸附。")
                            .font(.system(size: 11)).foregroundColor(K.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Toggle(isOn: $s.batterySaver) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("使用電池時省電")
                        Text("沒接電源時，系統分頁只顯示 Mac 與耳機的電量，不監控 CPU、記憶體、網路；接上電源後自動恢復。")
                            .font(.system(size: 11)).foregroundColor(K.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            hint("關掉的分頁不會出現在島上。至少要留一個分頁。")
        }
    }

    static let pages = NotchRootView.tabs

    private var lyrics: some View {
        VStack(alignment: .leading, spacing: 14) {
            card("顯示") {
                slider("歌詞大小", value: $s.lyricFontScale, range: 0.6...1.5, step: 0.05,
                       text: "\(Int((s.lyricFontScale * 100).rounded()))%")
                Toggle("顯示翻譯", isOn: $s.showTranslation)
                if s.showTranslation {
                    row("翻譯排列") { IslandSegmented(selection: $s.translationSideBySide, options: [(false, String(localized: "上下")), (true, String(localized: "左右"))]) }
                    Toggle("翻譯轉為繁體中文", isOn: $s.translationTraditional)
                }
            }
            card("同步") {
                HStack {
                    slider("時間微調", value: $s.lyricLead, range: -1...1, step: 0.05, text: String(format: String(localized: "%+.2f 秒"), s.lyricLead))
                    Button("重設") { s.resetLyricLead() }.buttonStyle(IslandButton())
                }
            }
            card("快取") {
                HStack {
                    Text("已快取歌詞")
                    Spacer()
                    Text("\(cachedCount) 首").monospacedDigit().foregroundColor(K.secondary)
                    Button("清除") { LyricCache.shared.clear(); cachedCount = LyricCache.shared.count() }.buttonStyle(IslandButton(danger: true))
                }
            }
            hint("字體大小與翻譯排列只影響收合狀態。歌詞比聲音慢就把時間微調往正值調。常聽的歌詞會保留；超過 14 天沒播放才清除。沒有翻譯的外語歌會用 macOS 內建翻譯，「譯」按鈕右上角會出現橘點。")
        }
    }

    private var notices: some View {
        VStack(alignment: .leading, spacing: 14) {
            card("島上提示") {
                Toggle("充電、低電量、低耗電模式、過熱", isOn: $s.batteryNotices)
                Toggle("音量、螢幕與鍵盤亮度、耳機連線", isOn: $s.volumeNotices)
                Toggle("網路斷線與恢復、外接螢幕", isOn: $s.systemNotices)
                Toggle("麥克風、相機開始使用（使用中島上亮小點）", isOn: $s.mediaUseNotices)
                Toggle(isOn: $s.claudeQuota) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AI 額度（額度分頁；Claude 用到 80%、90% 時提示）")
                        Text("讀取 UsageView 的額度檔與快取（百分比、重置時間、方案、本機花費），不讀登入資訊、不連網。")
                            .font(.system(size: 11)).foregroundColor(K.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if s.claudeQuota {
                    if let r = quota.reading {
                        Label(ClaudeQuota.statusText(r, now: Date()), systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11)).foregroundColor(K.secondary)
                    } else {
                        HStack(alignment: .top) {
                            Text("需要 UsageView 提供額度：安裝後在它的設定打開「從 Claude Code 狀態列讀取額度」，用一次 Claude Code 就會出現。")
                                .font(.system(size: 11)).foregroundColor(.flatAmber).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button("取得 UsageView") {
                                if let u = URL(string: "https://github.com/liaw-boy/UsageView") { NSWorkspace.shared.open(u) }
                            }
                            .buttonStyle(IslandButton())
                        }
                    }
                }
                Toggle("會議即將開始（行事曆）", isOn: $s.meetingAlerts)
            }
            card("按鍵") {
                Toggle(isOn: $s.takeOverMediaKeys) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("由島處理音量與亮度鍵")
                        Text("按音量、螢幕亮度、鍵盤背光鍵時只顯示島上的提示，不出現系統原本的提示。需要在「系統設定 › 隱私權與安全性 › 輔助使用」允許 GrindIsland。按 ⌥⇧ 可以細調。")
                            .font(.system(size: 11)).foregroundColor(K.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if s.takeOverMediaKeys && !axTrusted {
                    HStack {
                        Text("尚未允許輔助使用，按鍵仍由系統處理").font(.system(size: 11)).foregroundColor(.flatAmber)
                        Spacer()
                        Button("打開設定") {
                            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(u) }
                        }
                        .buttonStyle(IslandButton())
                    }
                }
            }
            .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in axTrusted = MediaKeys.shared.trusted }
            hint("提示只在島上短暫出現，不發出聲音。其他 app 的通知（訊息、郵件）macOS 不開放讀取，所以不會顯示在島上。")
        }
    }

    private var shelfPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            card("暫存檔案") {
                HStack {
                    Text("目前暫存")
                    Spacer()
                    Text("\(shelf.items.count) 個").monospacedDigit().foregroundColor(K.secondary)
                    Button("全部移除") { shelf.clear() }.buttonStyle(IslandButton(danger: true))
                        .disabled(shelf.items.isEmpty).opacity(shelf.items.isEmpty ? 0.4 : 1)
                }
                HStack {
                    Text("Taildrop")
                    Spacer()
                    Text(Taildrop.cli != nil ? "已偵測到 Tailscale" : "未安裝 Tailscale").foregroundColor(K.secondary)
                }
            }
            hint("暫存只記住檔案位置，不複製也不移動原檔；24 小時後自動移除。")
        }
    }

    /// What GrindIsland keeps on this Mac, each with a way to clear it.
    private var privacy: some View {
        VStack(alignment: .leading, spacing: 14) {
            card("存在這台 Mac 的資料") {
                dataRow("歌詞快取", "播放過的歌詞，14 天沒播放自動刪除", "\(cachedCount) 首", empty: cachedCount == 0) {
                    LyricCache.shared.clear(); cachedCount = LyricCache.shared.count()
                }
                dataRow("暫存的檔案", "只記檔案位置，清除不會刪除原檔", "\(shelf.items.count) 個", empty: shelf.items.isEmpty) {
                    shelf.clear()
                }
                dataRow("常用倒數", "你取名儲存的倒數", "\(countdowns.items.count) 個", empty: countdowns.items.isEmpty) {
                    countdowns.clear()
                }
                dataRow("耳機型號記錄", "讓耳機重新連線時立刻顯示正確型號", "\(modelsKnown) 副", empty: modelsKnown == 0) {
                    VolumeMonitor.forgetModels(); modelsKnown = 0
                }
                dataRow("剪貼簿歷史", "只在記憶體，超過保留時間自動清掉",
                        clip.items.isEmpty ? "\(0) 筆" : "\(clip.items.count) 筆・約 \(ByteCountFormatter.string(fromByteCount: Int64(clip.bytes), countStyle: .memory))", empty: clip.items.isEmpty) {
                    clip.clear()
                }
            }
            card("不另外儲存") {
                Text("截圖暫存區、行事曆與提醒事項、系統資訊、Claude 額度（UsageView 寫在 ~/.claude 的額度檔）：都是需要時才讀，不複製也不另外保存（截圖的「自動清除」打開時，舊截圖會移到垃圾桶）。行程與提醒事項只在你新增、修改、刪除或勾選完成時才會變更，並由 macOS 同步到你的帳號。會連網的只有三處：歌詞查詢把歌名與歌手送到網易雲音樂或 LRCLIB、播放 Spotify 時從 Spotify 的圖片伺服器下載封面，以及每天到 GitHub 檢查新版本；其餘資料都不會離開這台 Mac。")
                    .font(.system(size: 12)).foregroundColor(.primary.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
            }
            card("權限與設定") {
                HStack {
                    Text("行事曆、提醒事項、輔助使用、控制其他 App")
                    Spacer()
                    Button("打開系統設定") {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") { NSWorkspace.shared.open(u) }
                    }
                    .buttonStyle(IslandButton())
                }
                HStack {
                    Text("所有設定還原為預設值")
                    Spacer()
                    Button("重設…") { confirmReset = true }.buttonStyle(IslandButton(danger: true))
                }
            }
        }
        .alert("重設所有設定？", isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button("重設並重新啟動", role: .destructive) { Self.resetAllSettings() }
        } message: {
            Text("所有選項會回到預設值，GrindIsland 會重新啟動。歌詞快取、暫存與常用倒數不受影響。")
        }
    }

    private func dataRow(_ title: LocalizedStringKey, _ note: LocalizedStringKey, _ amount: LocalizedStringKey, empty: Bool, clear: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(note).font(.system(size: 11)).foregroundColor(K.secondary)
            }
            Spacer()
            Text(amount).monospacedDigit().foregroundColor(K.secondary)
            Button("清除", action: clear).buttonStyle(IslandButton(danger: true)).disabled(empty).opacity(empty ? 0.4 : 1)
        }
    }

    /// Fixed links only (never built from input).
    static func openLink(_ s: String) { if let u = URL(string: s) { NSWorkspace.shared.open(u) } }

    /// Clears this app's preferences (except the shelf list, saved countdowns and earbud models, cleared above if wanted) and relaunches.
    static func resetAllSettings() {
        let domain = AppLanguage.appDomain
        let keep: Set<String> = ["shelfItems", "earbudModels", SavedCountdowns.storeKey]
        let old = UserDefaults.standard.persistentDomain(forName: domain) ?? [:]
        UserDefaults.standard.setPersistentDomain(old.filter { keep.contains($0.key) }, forName: domain)
        relaunch()
    }

    /// Quit first, then open again from a detached shell once this copy is gone (a recording may still be closing its
    /// file, 20 s at most): a new copy started while this one runs would find the hot keys still taken.
    static func relaunch() {
        // The path and process id go in as arguments ($0, $1), not into the script.
        if Bundle.main.bundleIdentifier != nil {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "i=0; while kill -0 \"$1\" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.2; i=$((i+1)); done; /usr/bin/open -n \"$0\"",
                           Bundle.main.bundlePath, String(ProcessInfo.processInfo.processIdentifier)]
            try? p.run()
        }
        NSApp.terminate(nil)
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 14) {
            card("GrindIsland") {
                HStack { Text("版本"); Spacer(); Text(Self.version).monospacedDigit().foregroundColor(K.secondary) }
                HStack { Text("授權"); Spacer(); Text("MIT，開放原始碼").foregroundColor(K.secondary) }
            }
            if Updater.shared.available {
                card("更新") {
                    Toggle("每天自動檢查新版本", isOn: Binding(get: { autoUpdate }, set: { autoUpdate = $0; Updater.shared.automaticChecks = $0 }))
                    HStack {
                        Text(Updater.shared.lastCheck.map { String(localized: "上次檢查：\($0.formatted(.dateTime.month().day().hour().minute()))") } ?? String(localized: "還沒檢查過"))
                            .font(.system(size: 11)).foregroundColor(K.secondary)
                        Spacer()
                        Button("檢查更新…") { Updater.shared.checkNow() }.buttonStyle(IslandButton())
                    }
                    Text("新版本從 GitHub 下載，安裝前會先驗證簽章，確認是原作者發布的。")
                        .font(.system(size: 11)).foregroundColor(K.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            card("連結") {
                HStack(spacing: 8) {
                    Button("GitHub 專案頁") { Self.openLink("https://github.com/liaw-boy/GrindIsland") }.buttonStyle(IslandButton())
                    Button("回報問題") { Self.openLink("https://github.com/liaw-boy/GrindIsland/issues") }.buttonStyle(IslandButton())
                    Button("版本紀錄") { Self.openLink("https://github.com/liaw-boy/GrindIsland/releases") }.buttonStyle(IslandButton())
                }
            }
            hint("會連網的只有：查歌詞（把歌名與歌手送到網易雲音樂或 LRCLIB）、播 Spotify 時下載封面，與檢查新版本（GitHub）。其他資料都只在這台 Mac，詳見「隱私」。")
        }
    }

    // MARK: Building blocks

    /// Like the island's system-page cards: a flat tint, continuous corners.
    private func card<C: View>(_ title: LocalizedStringKey, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundColor(K.secondary).textCase(.uppercase)
            VStack(alignment: .leading, spacing: 12) { c() }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(K.card))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(K.cardLine, lineWidth: 0.5))
        }
    }

    /// The labels' column; English words are longer.
    private static let labelWidth: CGFloat = AppLanguage.showsChinese ? 64 : 120

    private func row<C: View>(_ label: LocalizedStringKey, @ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 12) {
            Text(label).frame(width: Self.labelWidth, alignment: .leading)
            c()
        }
    }

    private func slider(_ label: LocalizedStringKey, value: Binding<Double>, range: ClosedRange<Double>, step: Double, text: String) -> some View {
        HStack(spacing: 12) {
            Text(label).frame(width: Self.labelWidth, alignment: .leading)
            IslandSlider(name: label, value: value, range: range, step: step)
            Text(text).monospacedDigit().foregroundColor(K.secondary).frame(width: 64, alignment: .trailing)
        }
    }

    private func hint(_ t: LocalizedStringKey) -> some View {
        Text(t).font(.system(size: 11)).foregroundColor(K.secondary).fixedSize(horizontal: false, vertical: true)
    }

}

final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    func show() {
        let w = window ?? Self.makeWindow()
        // A fresh view each time it opens: its @State (login item, cache count, update checks) is read again.
        if !w.isVisible && !w.isMiniaturized { Self.put(NSHostingController(rootView: SettingsView()), in: w) }
        if window == nil { w.center(); window = w }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    static func makeWindow() -> NSWindow {
        // 600 for the pages and 32 for the title bar, which SwiftUI keeps free.
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 632),
                         styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: true)
        w.title = String(localized: "GrindIsland 設定")
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        // SwiftUI does not notice that the window closed: without this the pages' 2 s timers go on until the app quits.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak w] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if let w, !w.isVisible { put(nil, in: w) } }   // once it has faded out
        }
        return w
    }

    /// AppKit fits the window to a new content before SwiftUI knows its size: the window keeps its place and size.
    static func put(_ content: NSViewController?, in w: NSWindow) {
        let frame = w.frame
        w.contentViewController = content
        w.setFrame(frame, display: false)
    }
}
