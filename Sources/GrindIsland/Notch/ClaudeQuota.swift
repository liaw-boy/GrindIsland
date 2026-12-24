import Foundation
import SwiftUI

/// Claude's 5-hour and 7-day usage limits, read from the file UsageView's status-line bridge writes after every Claude
/// Code reply (`~/.claude/usageview-rate-limits.json`: only percentages and reset times). No credentials, no network:
/// without that file there is simply no card. Shown on the 系統 page; a notice when a limit passes 80% and 90%.
final class ClaudeQuota: ObservableObject {
    static let shared = ClaudeQuota()

    struct Window: Equatable {
        var used: Int          // 0…100
        var resetsAt: Date
    }
    struct Reading: Equatable {
        var fiveHour: Window?
        var sevenDay: Window?
        var writtenAt: Date
    }

    @Published private(set) var reading: Reading?
    private var timer: Timer?
    private var lastSeen: Reading?   // for crossing marks; the first reading after launch is never announced
    static let marks = [80, 90]

    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/usageview-rate-limits.json")
    }

    func start() {
        guard timer == nil else { return }
        load()
        timer = Timer.commonModeTimer(interval: 30, repeats: true) { [weak self] _ in self?.load() }
    }

    private func load() {
        guard AppSettings.shared.claudeQuota else { reading = nil; lastSeen = nil; return }
        DispatchQueue.global(qos: .utility).async {
            let url = Self.fileURL
            // A small file we know the shape of; anything else is ignored.
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            let new = size > 0 && size < 64_000 ? (try? Data(contentsOf: url)).flatMap(Self.parse) : nil
            DispatchQueue.main.async { self.apply(new) }
        }
    }

    private func apply(_ new: Reading?) {
        if reading != new { reading = new }
        guard let new = new else { return }
        defer { lastSeen = new }
        guard let old = lastSeen, AppSettings.shared.claudeQuota,
              let note = Self.notice(old: old, new: new, now: Date()) else { return }
        NoticeCenter.shared.post(note, seconds: 4)
    }

    // MARK: Pure

    static func parse(_ data: Data) -> Reading? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let limits = root["rate_limits"] as? [String: Any] else { return nil }
        func window(_ key: String) -> Window? {
            guard let w = limits[key] as? [String: Any],
                  let used = (w["used_percentage"] as? NSNumber)?.doubleValue,
                  let resets = (w["resets_at"] as? NSNumber)?.doubleValue else { return nil }
            return Window(used: Int(min(max(used, 0), 100).rounded()), resetsAt: Date(timeIntervalSince1970: resets))
        }
        let r = Reading(fiveHour: window("five_hour"), sevenDay: window("seven_day"),
                        writtenAt: Date(timeIntervalSince1970: (root["written_at"] as? NSNumber)?.doubleValue ?? 0))
        return r.fiveHour == nil && r.sevenDay == nil ? nil : r
    }

    /// What is used now: a window whose reset time has passed counts as 0 until Claude Code reports again.
    static func current(_ w: Window?, now: Date) -> Int? {
        guard let w = w else { return nil }
        return w.resetsAt <= now ? 0 : w.used
    }

    /// The highest mark (80, 90) one of the windows just reached, as a notice.
    static func notice(old: Reading, new: Reading, now: Date) -> IslandNotice? {
        let pairs: [(String, Window?, Window?)] = [(String(localized: "5 小時"), old.fiveHour, new.fiveHour), (String(localized: "7 天"), old.sevenDay, new.sevenDay)]
        for (name, o, n) in pairs {
            guard let n = n, let after = current(n, now: now) else { continue }
            let before = current(o, now: now) ?? 0
            guard let mark = marks.filter({ before < $0 && after >= $0 }).max() else { continue }
            return IslandNotice(icon: "gauge.with.dots.needle.67percent", tint: mark >= 90 ? .red : .orange,
                                title: String(localized: "Claude 額度"), detail: String(localized: "\(name)已用 \(after)%，\(resetText(n.resetsAt, now: now))重置"),
                                trailing: "\(after)%")
        }
        return nil
    }

    /// Settings line: "已連到 UsageView，最後更新：5 分鐘前" (updates only come with Claude Code replies).
    static func statusText(_ r: Reading, now: Date) -> String {
        let m = max(0, AIUsage.whole(now.timeIntervalSince(r.writtenAt)) / 60)
        let ago = m < 1 ? String(localized: "剛剛") : m < 60 ? String(localized: "\(m) 分鐘前") : m < 1440 ? String(localized: "\(m / 60) 小時前") : String(localized: "\(m / 1440) 天前")
        return String(localized: "已連到 UsageView，最後更新：\(ago)（用 Claude Code 時才會更新）")
    }

    /// "2:15" / "0:40" / "3 天": for the narrow card.
    static func shortReset(_ date: Date, now: Date) -> String {
        let s = max(0, AIUsage.whole(date.timeIntervalSince(now)))
        return s >= 86_400 ? String(localized: "\(String(s / 86_400)) 天") : String(format: "%d:%02d", s / 3600, s / 60 % 60)
    }

    /// "2 小時 15 分後" / "40 分後" / "3 天後".
    static func resetText(_ date: Date, now: Date) -> String {
        let s = max(0, AIUsage.whole(date.timeIntervalSince(now)))
        if s >= 86_400 { return String(localized: "\(String(s / 86_400)) 天後") }
        if s >= 3600 { return String(localized: "\(s / 3600) 小時 \(s / 60 % 60) 分後") }
        return String(localized: "\(max(1, s / 60)) 分後")
    }
}

/// The expanded "額度" page: with UsageView's cache, one card per AI (every limit as a bar) and the spend across all of
/// them; with only Claude's status-line file, its 5-hour and 7-day windows side by side.
struct QuotaPageView: View {
    @ObservedObject private var quota = ClaudeQuota.shared
    @ObservedObject private var usage = AIUsage.shared
    /// 0 額度, 1 用量, 2 時段. Owned by NotchRootView: a two-finger swipe runs through these sides and the tabs as one row.
    @Binding var mode: Int
    @ObservedObject private var settings = AppSettings.shared
    private static let tint = Color(red: 0.85, green: 0.47, blue: 0.34)

    var body: some View {
        Group {
            if !settings.claudeQuota {
                empty("Claude 額度已在設定關閉", detail: "設定 › 提示 › Claude 額度")
            } else if !usage.providers.isEmpty {
                TimelineView(.periodic(from: .now, by: 30)) { ctx in allAIs(usage.providers, now: ctx.date) }
            } else if let r = quota.reading {
                // The countdowns move on by the minute.
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    VStack(spacing: 8) {
                        HStack(spacing: 10) {
                            window("5 小時", r.fiveHour, now: ctx.date)
                            window("7 天", r.sevenDay, now: ctx.date)
                        }
                        Text(ClaudeQuota.statusText(r, now: ctx.date))
                            .font(.system(size: 9.5)).foregroundColor(.white.opacity(0.55)).lineLimit(1)
                    }
                }
            } else {
                empty("還沒有額度資料", detail: "需要 UsageView：在它的設定打開「從 Claude Code 狀態列讀取額度」，用一次 Claude Code 就會出現。")
            }
        }
        .padding(.horizontal, 22).padding(.top, 4).padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Every AI (UsageView's cache)

    private func allAIs(_ ps: [AIUsage.Provider], now: Date) -> some View {
        let t = AIUsage.totals(ps)
        let days = AIUsage.daily(ps, today: now)
        return VStack(spacing: 6) {
            // Both sides are laid out and only one shown: the cards take the taller side's height, so the switch and
            // the totals stay put when flipping between 額度 and 用量.
            ZStack {
                side(0) {
                    HStack(spacing: 8) {
                        ForEach(ps, id: \.provider) { aiCard($0, now: now) }
                    }
                }
                side(1) {
                    HStack(spacing: 8) {
                        dailyCard(days, outlook: AIUsage.monthOutlook(ps, now: now))
                        modelsCard(AIUsage.topModels(ps)).frame(width: 220)
                    }
                }
                side(2) {
                    let grid = AIUsage.hourly(ps, now: now)
                    HStack(spacing: 8) {
                        // Square cells: the heatmap is as wide as its grid, the habits card takes the rest.
                        hoursCard(grid, now: now).fixedSize(horizontal: true, vertical: false)
                        // Cost over the same 7 days as the request grid (UsageView's weekCostUSD spans 8 calendar days).
                        habitsCard(grid, weekCost: days.suffix(7).map(\.cost).reduce(0, +),
                                   subagents: AIUsage.subagentShare(ps), now: now)
                    }
                }
            }
            HStack(spacing: 12) {
                modeSwitch
                Spacer(minLength: 0)
                spend(String(localized: "今天"), t.today)
                spend(String(localized: "本週"), t.week)
                // UsageView's "month" is the last 30 days, not this calendar month (the 用量 header projects that).
                spend(String(localized: "30 天"), t.month)
            }
        }
        .help(ps.map(\.fetchedAt).max().map { String(localized: "UsageView 更新於 \($0.formatted(date: .omitted, time: .shortened))") } ?? "")
    }

    /// One side of the page: always laid out (it sizes the cards), visible and clickable only when chosen.
    private func side<Content: View>(_ value: Int, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .opacity(mode == value ? 1 : 0)
            // Sides sit in a row: the next one comes in from the right, as the fingers move.
            .offset(x: CGFloat(value - mode) * 36)
            .allowsHitTesting(mode == value)
            .accessibilityHidden(mode != value)
    }

    /// Switching sides: a soft spring, so the slide eases in and settles without a bounce.
    static let flip = Animation.spring(response: 0.42, dampingFraction: 0.88)
    @Namespace private var switchSpace

    /// How many sides the page has now: the three only with UsageView's cache (else the Claude-only view).
    static var sides: Int { AppSettings.shared.claudeQuota && !AIUsage.shared.providers.isEmpty ? 3 : 1 }

    /// A low three-way switch: the bottom row has no room for the full-size one.
    private var modeSwitch: some View {
        HStack(spacing: 2) {
            ForEach([(0, String(localized: "額度")), (1, String(localized: "用量")), (2, String(localized: "時段"))], id: \.0) { value, label in
                Text(label).font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(mode == value ? .black : .white.opacity(0.6))
                    .padding(.horizontal, 9).frame(height: 16)
                    .background {
                        // One highlight that glides to the chosen side instead of jumping.
                        if mode == value { Capsule().fill(Color.white.opacity(0.85)).matchedGeometryEffect(id: "pill", in: switchSpace) }
                    }
                    .contentShape(Capsule())
                    .onTapGesture { withAnimation(Self.flip) { mode = value } }
                    .accessibilityAddTraits(mode == value ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }

    /// 用量: spend per day for the last 30 days, today brightest.
    private func dailyCard(_ days: [(day: Date, cost: Double, parts: [(provider: String, cost: Double)])],
                           outlook: (monthToDate: Double, projected: Double, todayVsAverage: Double?)?) -> some View {
        let top = max(days.map(\.cost).max() ?? 0, 0.01)
        // The AIs that spent anything in these days, in card order: the legend.
        let shown = days.flatMap { $0.parts.map(\.provider) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text("近 30 天每日花費").font(.system(size: 11, weight: .semibold)).foregroundColor(Self.tint)
                Spacer(minLength: 4)
                Text(Self.outlookText(outlook) ?? String(localized: "最高 \(AIUsage.cost(top))"))
                    .font(.system(size: 9)).monospacedDigit().foregroundColor(.white.opacity(0.55)).lineLimit(1)
                    .help(outlook.map { String(localized: "本月至今 \(AIUsage.cost($0.monthToDate))；推估＝至今＋近 7 天日均 × 剩餘天數。最高單日 \(AIUsage.cost(top))") } ?? "")
            }
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                    dayBar(d, top: top, today: i == days.count - 1)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            HStack(spacing: 6) {
                Text(days.first.map { $0.day.formatted(.dateTime.month(.defaultDigits).day()) } ?? "")
                Spacer(minLength: 2)
                ForEach(shown, id: \.self) { id in
                    HStack(spacing: 3) {
                        Circle().fill(Self.tint(id)).frame(width: 5, height: 5)
                        Text(AIUsage.name(id)).lineLimit(1)
                    }
                }
                Spacer(minLength: 2)
                Text("今天")
            }
            .font(.system(size: 8.5)).foregroundColor(.white.opacity(0.55))
        }
        .modifier(QuotaCard())
    }

    /// "本月推估 $2,300 · 今天 1.8× 均值": where the month is heading and how today compares.
    private static func outlookText(_ o: (monthToDate: Double, projected: Double, todayVsAverage: Double?)?) -> String? {
        guard let o = o else { return nil }
        let ratio = o.todayVsAverage.map { " · " + String(localized: "今天 \(String(format: "%.1f", min($0, 99)))× 均值") } ?? ""
        return String(localized: "本月推估 \(AIUsage.cost(o.projected))") + ratio
    }

    /// Row label of the 7×24 grid: 今 for today, otherwise the weekday; `long`: "今天" / "週二".
    private static func dayLabel(_ row: Int, now: Date, long: Bool = false) -> String {
        guard row < 6 else { return long ? String(localized: "今天") : String(localized: "今") }
        let cal = Calendar.current
        let day = cal.date(byAdding: .day, value: row - 6, to: now) ?? now
        return (long ? cal.shortStandaloneWeekdaySymbols : cal.veryShortStandaloneWeekdaySymbols)[(cal.component(.weekday, from: day) - 1) % 7]
    }

    /// 時段: tokens per hour over the last 7 days, every AI together; brighter = more.
    private func hoursCard(_ grid: (tokens: [Int], requests: [Int]), now: Date) -> some View {
        let top = Double(max(grid.tokens.max() ?? 0, 1))
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text("近 7 天時段").font(.system(size: 11, weight: .semibold)).foregroundColor(Self.tint)
                Spacer(minLength: 4)
                Text("每格 1 小時 · 越亮用越多").font(.system(size: 9)).foregroundColor(.white.opacity(0.55)).lineLimit(1)
            }
            VStack(spacing: 1.5) {
                ForEach(0..<7, id: \.self) { row in
                    HStack(spacing: 4) {
                        // Held to the cell height: the label's own line height would stretch every row.
                        Text(Self.dayLabel(row, now: now)).font(.system(size: 7)).foregroundColor(.white.opacity(0.55)).frame(width: 9, height: 7)
                        HStack(spacing: 1.5) {
                            ForEach(0..<24, id: \.self) { h in
                                let v = grid.tokens[row * 24 + h]
                                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                    .fill(v == 0 ? Color.white.opacity(0.06) : Self.tint.opacity(0.25 + 0.75 * Double(v) / top))
                                    .frame(width: 7, height: 7)
                                    .help("\(Self.dayLabel(row, now: now, long: true)) \(h):00 · \(AIUsage.tokens(v)) tokens · \(grid.requests[row * 24 + h]) 次")
                            }
                        }
                    }
                }
            }
            HStack(spacing: 4) {
                Color.clear.frame(width: 9, height: 1)
                HStack(spacing: 1.5) {
                    ForEach(0..<24, id: \.self) { h in
                        Color.clear.frame(width: 7, height: 9)
                            .overlay(alignment: .leading) { if h % 6 == 0 { Text("\(h)").fixedSize() } }
                    }
                }
            }
            .font(.system(size: 7.5)).foregroundColor(.white.opacity(0.55))
        }
        .modifier(QuotaCard())
    }

    /// 時段 side, right: the busiest hour, this week's requests, cost per request and the sub-agents' share.
    private func habitsCard(_ grid: (tokens: [Int], requests: [Int]), weekCost: Double, subagents: Double?, now: Date) -> some View {
        let requests = grid.requests.reduce(0, AIUsage.add)
        let busy = AIUsage.busiest(grid.tokens)
        func row(_ label: LocalizedStringKey, _ value: String, help: LocalizedStringKey) -> some View {
            HStack(spacing: 4) {
                Text(label).font(.system(size: 9.5)).foregroundColor(.white.opacity(0.55))
                Spacer(minLength: 2)
                Text(value).font(.system(size: 10, weight: .semibold)).monospacedDigit().foregroundColor(.white)
            }
            .lineLimit(1)
            .help(help)
        }
        return VStack(alignment: .leading, spacing: 5) {
            Text("使用習慣").font(.system(size: 11, weight: .semibold)).foregroundColor(Self.tint)
            row("最忙時段", busy.map { String(localized: "\(Self.dayLabel($0.day, now: now, long: true)) \($0.hour) 時") } ?? "—",
                help: "近 7 天 token 最多的一小時")
            row("本週請求", requests > 0 ? String(localized: "\(requests.formatted()) 次") : "—", help: "近 7 天（含今天）各 AI 的回覆次數")
            row("每次平均", requests > 0 ? AIUsage.cost(weekCost / Double(requests)) : "—", help: "近 7 天花費 ÷ 近 7 天請求")
            row("子代理占比", subagents.map { "\(Int(($0 * 100).rounded()))%" } ?? "—", help: "近 30 天子代理（subagent）用掉的 token 占比；沒有子代理用量時顯示 —")
            Spacer(minLength: 0)
        }
        .modifier(QuotaCard())
    }

    /// One day: a stack of each AI's spend in its card colour (the first card's AI at the bottom), today brightest.
    private func dayBar(_ d: (day: Date, cost: Double, parts: [(provider: String, cost: Double)]), top: Double, today: Bool) -> some View {
        VStack(spacing: 0) {
            if d.parts.isEmpty {
                Rectangle().fill(Color.white.opacity(0.12)).frame(height: 2)
            }
            ForEach(Array(d.parts.reversed().enumerated()), id: \.offset) { _, part in
                Rectangle().fill(Self.tint(part.provider).opacity(today ? 1 : 0.6))
                    .frame(height: 52 * CGFloat(part.cost / top))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 2, alignment: .bottom)
        .clipShape(RoundedRectangle(cornerRadius: 1.5, style: .continuous))
        .contentShape(Rectangle())
        .help(([d.day.formatted(.dateTime.month().day()) + String(localized: "：") + AIUsage.cost(d.cost)]
               + d.parts.map { "\(AIUsage.name($0.provider)) \(AIUsage.cost($0.cost))" }).joined(separator: "\n"))
    }

    /// 用量: this week's models across every AI.
    private func modelsCard(_ models: [(name: String, cost: Double, tokens: Int)]) -> some View {
        let top = max(models.first?.cost ?? 0, 0.01)
        return VStack(alignment: .leading, spacing: 2) {
            Text("本週模型").font(.system(size: 11, weight: .semibold)).foregroundColor(Self.tint)
            if models.isEmpty {
                Spacer(minLength: 0)
                Text("本週還沒有用量").font(.system(size: 10)).foregroundColor(.white.opacity(0.55))
                Spacer(minLength: 0)
            }
            ForEach(models, id: \.name) { m in
                VStack(spacing: 2) {
                    HStack(spacing: 4) {
                        Text(m.name).font(.system(size: 9.5, weight: .medium)).foregroundColor(.white.opacity(0.75))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 2)
                        Text(AIUsage.cost(m.cost)).font(.system(size: 9.5, weight: .semibold)).monospacedDigit().foregroundColor(.white)
                        Text(AIUsage.tokens(m.tokens)).font(.system(size: 8.5)).monospacedDigit()
                            .foregroundColor(.white.opacity(0.55)).frame(minWidth: 44, alignment: .trailing)
                    }
                    .lineLimit(1)
                    GeometryReader { g in
                        Capsule().fill(Self.tint.opacity(0.6)).frame(width: max(2, g.size.width * CGFloat(m.cost / top)))
                    }
                    .frame(height: 2)
                }
            }
            Spacer(minLength: 0)
        }
        .modifier(QuotaCard())
    }

    private func aiCard(_ p: AIUsage.Provider, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(AIUsage.name(p.provider)).font(.system(size: 11, weight: .semibold)).foregroundColor(Self.tint(p.provider)).lineLimit(1)
                if let plan = p.planName, !p.lines.isEmpty {
                    Text(plan).font(.system(size: 9)).foregroundColor(.white.opacity(0.55)).lineLimit(1)
                }
            }
            if p.lines.isEmpty, let s = p.localSpend {
                // No limits (OpenCode): what it has spent.
                Spacer(minLength: 0)
                Text(AIUsage.cost(s.todayCostUSD)).font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundColor(.white).lineLimit(1).minimumScaleFactor(0.6)
                Text("今天花費・本月 \(AIUsage.cost(s.monthCostUSD))").font(.system(size: 9)).foregroundColor(.white.opacity(0.55)).lineLimit(1)
                Spacer(minLength: 0)
            } else {
                // The island's height is fixed: four rows fit, the rest fold into one 「另 N 項」row.
                let fit = AIUsage.cardLines(p.lines, limit: 4, now: now)
                VStack(spacing: 2) {
                    // ids come from another app's file and may repeat: key by position.
                    ForEach(Array(fit.shown.enumerated()), id: \.offset) { lineRow($0.element, tint: Self.tint(p.provider), now: now) }
                    if !fit.hidden.isEmpty { moreRow(fit.hidden, now: now) }
                }
                Spacer(minLength: 0)
            }
        }
        .modifier(QuotaCard())
    }

    /// One colour per AI, so the cards tell apart at a glance (red / orange stay for 80% and 90%).
    private static func tint(_ provider: String) -> Color {
        switch provider {
        case "claude": return tint
        case "codex": return Color(red: 0.45, green: 0.85, blue: 0.65)
        case "antigravity": return Color(red: 0.45, green: 0.66, blue: 1)
        default: return Color(white: 0.75)
        }
    }

    private func lineRow(_ l: AIUsage.Line, tint: Color, now: Date) -> some View {
        let used = AIUsage.shownPercent(l, now: now)
        let color: Color = used >= 90 ? .red : used >= 80 ? .orange : tint
        // Name, use and time to reset on one line, a thin bar under it: four limits still fit in a card.
        return VStack(spacing: 1) {
            HStack(spacing: 4) {
                Text(l.label).font(.system(size: 9, weight: .medium)).foregroundColor(.white.opacity(0.6))
                    .lineLimit(1).truncationMode(.middle)   // never smaller than the other rows
                Spacer(minLength: 2)
                Text("\(used)%").font(.system(size: 9.5, weight: .semibold)).monospacedDigit().foregroundColor(.white)
                if let out = AIUsage.runsOut(used: l.usedPercent, resetsAt: l.resetsAt, period: l.periodSeconds, now: now) {
                    // At this pace it runs out before it resets: say when, in orange.
                    Text("\(AIUsage.span(out.timeIntervalSince(now)))用完").font(.system(size: 9, weight: .semibold)).monospacedDigit()
                        .foregroundColor(.orange).frame(minWidth: 28, alignment: .trailing)
                } else if let r = l.resetsAt, r > now {
                    Text(ClaudeQuota.shortReset(r, now: now)).font(.system(size: 9)).monospacedDigit()
                        .foregroundColor(.white.opacity(0.55)).frame(minWidth: 28, alignment: .trailing)
                }
            }
            .lineLimit(1)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(color.gradient).frame(width: g.size.width * CGFloat(min(max(Double(used) / 100, 0.02), 1)))
                }
            }
            .frame(height: 3)
        }
        .help(lineHelp(l, now: now))
    }

    /// The limits that did not fit: their count, each one's use on hover.
    private func moreRow(_ hidden: [AIUsage.Line], now: Date) -> some View {
        let used = { AIUsage.shownPercent($0, now: now) }
        let top = hidden.map(used).max() ?? 0
        return HStack(spacing: 4) {
            Text("另 \(hidden.count) 項").font(.system(size: 9, weight: .medium)).foregroundColor(.white.opacity(0.55))
            Spacer(minLength: 2)
            // Same warning colours as a limit row, so a folded limit near its end still stands out.
            Text("最高 \(top)%").font(.system(size: 9, weight: top >= 80 ? .semibold : .regular)).monospacedDigit()
                .foregroundColor(top >= 90 ? .red : top >= 80 ? .orange : .white.opacity(0.55))
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .help(hidden.map { $0.label + String(localized: "：") + "\(used($0))%" }.joined(separator: "\n"))
    }

    private func lineHelp(_ l: AIUsage.Line, now: Date) -> String {
        guard let r = l.resetsAt else { return l.label }
        var text = String(localized: "\(l.label)：\(ClaudeQuota.resetText(r, now: now))重置（\(r.formatted(.dateTime.weekday(.abbreviated).hour().minute()))）")
        if let out = AIUsage.runsOut(used: l.usedPercent, resetsAt: r, period: l.periodSeconds, now: now) {
            text += String(localized: "\n照目前速度約 \(ClaudeQuota.resetText(out, now: now))用完（估算）")
        }
        return text
    }

    private func spend(_ title: String, _ t: AIUsage.Totals) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.system(size: 9.5, weight: .semibold)).foregroundColor(Self.tint)
            Text(AIUsage.cost(t.cost)).font(.system(size: 10, weight: .semibold)).monospacedDigit().foregroundColor(.white)
        }
        .lineLimit(1)
        .help("\(title) \(AIUsage.tokens(t.tokens)) tokens")
    }

    // MARK: Claude only (status-line file)

    private func window(_ title: LocalizedStringKey, _ w: ClaudeQuota.Window?, now: Date) -> some View {
        let used = ClaudeQuota.current(w, now: now)
        let color: Color = (used ?? 0) >= 90 ? .red : (used ?? 0) >= 80 ? .orange : Self.tint
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundColor(Self.tint)
                Spacer(minLength: 4)
                if let w = w {
                    Text("\(ClaudeQuota.resetText(w.resetsAt, now: now))重置")
                        .font(.system(size: 10)).monospacedDigit().foregroundColor(.white.opacity(0.55)).lineLimit(1)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(used.map(String.init) ?? "—").font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundColor(.white).contentTransition(.numericText())
                Text("%").font(.system(size: 12, weight: .medium)).foregroundColor(.white.opacity(0.55))
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(color.gradient).frame(width: g.size.width * CGFloat(min(max(Double(used ?? 0) / 100, 0.02), 1)))
                }
            }
            .frame(height: 7)
            if let w = w {
                Text("重置時間：\(w.resetsAt.formatted(.dateTime.weekday(.abbreviated).hour().minute()))")
                    .font(.system(size: 9.5)).foregroundColor(.white.opacity(0.55)).lineLimit(1)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.white.opacity(0.055)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Color.white.opacity(0.06), lineWidth: 0.5))
    }

    private func empty(_ title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "sparkles").font(.system(size: 22, weight: .medium)).foregroundColor(Self.tint)
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundColor(.white.opacity(0.8))
            Text(detail).font(.system(size: 10.5)).foregroundColor(.white.opacity(0.55)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}


/// The cards on the 額度 page.
private struct QuotaCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10).padding(.vertical, 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.white.opacity(0.055)))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Color.white.opacity(0.06), lineWidth: 0.5))
    }
}
