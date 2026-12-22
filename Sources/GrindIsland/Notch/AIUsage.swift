import Foundation

/// Every AI's limits and local spend, read from the cache UsageView keeps (`~/Library/Caches/QuotaBar/snapshots.json`:
/// percentages, reset times, plan names and token / cost totals; no credentials). No network; without the file the
/// 額度 page falls back to Claude's status-line file (`ClaudeQuota`).
final class AIUsage: ObservableObject {
    static let shared = AIUsage()

    struct Line: Decodable, Equatable {
        let id: String
        let label: String
        let usedPercent: Double
        let resetsAt: Date?
        let periodSeconds: Double?
    }
    struct Model: Decodable, Equatable {
        let model: String
        let todayCostUSD: Double, weekCostUSD: Double, monthCostUSD: Double
        let todayTokens: Int, weekTokens: Int, monthTokens: Int
    }
    struct Day: Decodable, Equatable {
        let date: String   // "yyyy-MM-dd", local day
        let tokens: Int
        let costUSD: Double
    }
    struct Spend: Decodable, Equatable {
        let todayCostUSD: Double, weekCostUSD: Double, monthCostUSD: Double
        let todayTokens: Int, weekTokens: Int, monthTokens: Int
        let models: [Model]?
        let dailyHistory: [Day]?
        /// Last 7 days × 24 hours (index = day * 24 + hour, today last), as of `hourlyAnchorDay` ("yyyy-MM-dd").
        let hourlyTokens: [Int]?
        let hourlyRequests: [Int]?
        let hourlyAnchorDay: String?
        /// 30-day tokens spent by sub-agents (Claude only).
        let sidechainTokens: Int?
    }
    struct Provider: Decodable, Equatable {
        let provider: String
        let lines: [Line]
        let fetchedAt: Date
        let planName: String?
        let localSpend: Spend?
    }
    struct Totals: Equatable { var cost: Double; var tokens: Int }

    @Published private(set) var providers: [Provider] = []
    private var timer: Timer?

    static var fileURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("QuotaBar/snapshots.json")
    }

    func start() {
        guard timer == nil else { return }
        load()
        timer = Timer.commonModeTimer(interval: 30, repeats: true) { [weak self] _ in self?.load() }
    }

    private func load() {
        guard AppSettings.shared.claudeQuota else { providers = []; return }
        DispatchQueue.global(qos: .utility).async {
            let url = Self.fileURL
            // Its usual size is tens of KB (hourly grids, per-model totals); anything far bigger is not what we expect.
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            let all = size > 0 && size < 4_000_000 ? (try? Data(contentsOf: url)).map(Self.parse) ?? [] : []
            // The cache keeps an AI's last numbers after UsageView stops tracking it: show only the tracked ones.
            let new = LaunchArgs.all.contains("--test-many-limits") ? Self.manyLimitsSample(now: Date())
                : Self.tracked(all, ids: UserDefaults(suiteName: Self.usageViewDefaults)?.stringArray(forKey: "trackedProviders"))
            DispatchQueue.main.async { if self.providers != new { self.providers = new } }
        }
    }

    /// `--test-many-limits` (debug builds only): three made-up AIs, one with more limits than a card has rows for.
    private static func manyLimitsSample(now: Date) -> [Provider] {
        func line(_ label: String, _ used: Double, _ hours: Double) -> Line {
            Line(id: label, label: label, usedPercent: used, resetsAt: now.addingTimeInterval(hours * 3600), periodSeconds: nil)
        }
        return [
            Provider(provider: "claude", lines: [line("5H", 36, 2), line("7D", 82, 90)], fetchedAt: now, planName: "Max 5x", localSpend: nil),
            Provider(provider: "codex", lines: [line("5H", 12, 3), line("7D", 30, 100)], fetchedAt: now, planName: "Plus", localSpend: nil),
            // Four limits at 80%+: one of them has to fold, and the 「另 N 項」row should still warn.
            Provider(provider: "antigravity", lines: [line("A · 5H", 20, 3), line("A · 7D", 85, 70), line("B · 5H", 0, 4),
                                                      line("B · 7D", 91, 96), line("C · 5H", 82, 2), line("C · 7D", 88, 120)],
                     fetchedAt: now, planName: "Pro", localSpend: nil),
        ]
    }

    /// UsageView's preferences (only its "trackedProviders" list is read).
    static let usageViewDefaults = "app.usageview.macos"

    // MARK: Pure

    // The files are written by another app (or anything running as this user): numbers far outside what they can mean
    // are clamped, so converting or adding them never traps.

    /// A Double as an Int, clamped (`Int(1e300)` would crash).
    static func whole(_ x: Double) -> Int { x.isFinite ? Int(min(max(x, -1e15), 1e15)) : 0 }
    /// A token count, 0…10^15.
    static func tokenCount(_ n: Int) -> Int { min(max(n, 0), 1_000_000_000_000_000) }
    /// Adds token counts, stopping at `Int.max` (how many entries there are is up to the file).
    static func add(_ a: Int, _ b: Int) -> Int {
        let (r, overflow) = a.addingReportingOverflow(b)
        return overflow ? .max : r
    }
    /// An amount in USD, 0…10^12.
    static func money(_ usd: Double) -> Double { usd.isFinite ? min(max(usd, 0), 1e12) : 0 }

    /// The providers UsageView tracks; no list saved means it tracks every AI (its own default).
    static func tracked(_ ps: [Provider], ids: [String]?) -> [Provider] {
        guard let ids = ids else { return ps }
        return ps.filter { ids.contains($0.provider) }
    }

    /// UsageView writes Swift's default JSON dates (seconds since 2001), which `JSONDecoder` reads as is.
    static func parse(_ data: Data) -> [Provider] {
        (try? JSONDecoder().decode([Provider].self, from: data)) ?? []
    }

    static func name(_ id: String) -> String {
        switch id {
        case "claude": return "Claude"
        case "codex": return "Codex"
        case "antigravity": return "Antigravity"
        case "opencode": return "OpenCode"
        default: return id.prefix(1).uppercased() + id.dropFirst()
        }
    }

    /// Today / this week / this month across every AI.
    static func totals(_ ps: [Provider]) -> (today: Totals, week: Totals, month: Totals) {
        let s = ps.compactMap(\.localSpend)
        func sum(_ cost: (Spend) -> Double, _ tokens: (Spend) -> Int) -> Totals {
            Totals(cost: s.map { money(cost($0)) }.reduce(0, +), tokens: s.map { tokenCount(tokens($0)) }.reduce(0, add))
        }
        return (sum(\.todayCostUSD, \.todayTokens), sum(\.weekCostUSD, \.weekTokens), sum(\.monthCostUSD, \.monthTokens))
    }

    /// The use a card shows: 0 once the window has reset, otherwise 0…100.
    static func shownPercent(_ l: Line, now: Date) -> Int {
        l.resetsAt.map { $0 <= now } == true ? 0 : whole(min(max(l.usedPercent, 0), 100).rounded())
    }

    /// The limits a card has room for: all of them if they fit in `limit` rows, otherwise `limit - 1` of them and one
    /// 「另 N 項」row for the rest. Limits at 80%+ or running out before they reset are kept first; order is kept.
    static func cardLines(_ lines: [Line], limit: Int, now: Date) -> (shown: [Line], hidden: [Line]) {
        guard lines.count > limit else { return (lines, []) }
        func urgent(_ l: Line) -> Bool {
            // Same number the card shows (rounded, 0 after a reset), so an orange 80% never folds away.
            shownPercent(l, now: now) >= 80 || runsOut(used: l.usedPercent, resetsAt: l.resetsAt, period: l.periodSeconds, now: now) != nil
        }
        // Among the urgent ones the fullest first (equal: file order), so an 88% never folds behind an 82%.
        let worstFirst = lines.indices.filter { urgent(lines[$0]) }.sorted {
            let a = shownPercent(lines[$0], now: now), b = shownPercent(lines[$1], now: now)
            return a != b ? a > b : $0 < $1
        }
        let ranked = worstFirst + lines.indices.filter { !urgent(lines[$0]) }
        let keep = Set(ranked.prefix(max(limit - 1, 0)))
        return (lines.indices.filter(keep.contains).map { lines[$0] }, lines.indices.filter { !keep.contains($0) }.map { lines[$0] })
    }

    /// When a limit runs out at its current pace (the average since its window began), if that comes before it resets.
    /// Nothing in a window's first tenth or at low use, where one burst would swing the guess wildly.
    static func runsOut(used: Double, resetsAt: Date?, period: Double?, now: Date) -> Date? {
        guard let reset = resetsAt, let period = period, period > 0, reset > now, used >= 5, used < 100 else { return nil }
        let elapsed = now.timeIntervalSince(reset.addingTimeInterval(-period))
        guard elapsed >= max(600, period / 10) else { return nil }
        let at = now.addingTimeInterval((100 - used) / (used / elapsed))
        return at < reset ? at : nil
    }

    /// Cost per day across every AI for the last `days` days, oldest first, today last (days without use are 0).
    static func daily(_ ps: [Provider], days: Int = 30, today: Date, calendar: Calendar = .current)
        -> [(day: Date, cost: Double, parts: [(provider: String, cost: Double)])] {
        let f = dayFormatter(calendar)
        // Per AI, in card order, so each day's bar can be split by colour.
        let perAI: [(provider: String, byDay: [String: Double])] = ps.map { p in
            var byDay: [String: Double] = [:]
            for d in p.localSpend?.dailyHistory ?? [] { byDay[d.date, default: 0] += money(d.costUSD) }
            return (p.provider, byDay)
        }
        let start = calendar.startOfDay(for: today)
        return (0..<days).reversed().compactMap { back in
            calendar.date(byAdding: .day, value: -back, to: start).map { day in
                let key = f.string(from: day)
                let parts = perAI.compactMap { a in a.byDay[key].flatMap { $0 > 0 ? (a.provider, $0) : nil } }
                return (day, parts.map(\.1).reduce(0, +), parts)
            }
        }
    }

    private static func dayFormatter(_ calendar: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        // Where a DST change skips midnight, a strict parse of that day returns nil.
        f.isLenient = true
        return f
    }

    /// Every AI's 7×24 grids added up, each first moved so its last row is today (UsageView caches them, so its anchor
    /// day can be behind). A grid that is not 7×24 or is dated after today is left out.
    static func hourly(_ ps: [Provider], now: Date, calendar: Calendar = .current) -> (tokens: [Int], requests: [Int]) {
        let f = dayFormatter(calendar)
        var tokens = [Int](repeating: 0, count: 168), requests = tokens
        for s in ps.compactMap(\.localSpend) {
            guard let text = s.hourlyAnchorDay, let anchor = f.date(from: text),
                  let shift = calendar.dateComponents([.day], from: calendar.startOfDay(for: anchor), to: calendar.startOfDay(for: now)).day,
                  shift >= 0 else { continue }
            func addShifted(_ grid: [Int]?, into total: inout [Int]) {
                guard let grid = grid, grid.count == 168 else { return }
                for i in 0..<168 where i + shift * 24 < 168 { total[i] = add(total[i], tokenCount(grid[i + shift * 24])) }
            }
            addShifted(s.hourlyTokens, into: &tokens)
            addShifted(s.hourlyRequests, into: &requests)
        }
        return (tokens, requests)
    }

    /// The busiest cell of a 7×24 grid (day 0 = six days ago, 6 = today); nil when it is all zero.
    static func busiest(_ grid: [Int]) -> (day: Int, hour: Int)? {
        guard let i = grid.indices.max(by: { grid[$0] < grid[$1] }), grid[i] > 0 else { return nil }
        return (i / 24, i % 24)
    }

    /// This calendar month so far, where it is heading (so far + the last 7 full days' average for each day left) and
    /// today against that average (nil without earlier spend). nil without any daily history.
    static func monthOutlook(_ ps: [Provider], now: Date, calendar: Calendar = .current)
        -> (monthToDate: Double, projected: Double, todayVsAverage: Double?)? {
        let history = ps.compactMap(\.localSpend).flatMap { $0.dailyHistory ?? [] }
        guard !history.isEmpty else { return nil }
        let f = dayFormatter(calendar)
        var byDay: [String: Double] = [:]
        for d in history { byDay[d.date, default: 0] += money(d.costUSD) }
        let today = calendar.startOfDay(for: now)
        func cost(_ back: Int) -> Double { calendar.date(byAdding: .day, value: -back, to: today).map { byDay[f.string(from: $0)] ?? 0 } ?? 0 }
        // shortcut: UsageView keeps about 30 days, so on the 31st the 1st can be missing; good enough for an estimate.
        let dayOfMonth = calendar.component(.day, from: today)
        let monthToDate = (0..<dayOfMonth).map(cost).reduce(0, +)
        let average = (1...7).map(cost).reduce(0, +) / 7
        let daysInMonth = calendar.range(of: .day, in: .month, for: today)?.count ?? 30
        return (monthToDate, monthToDate + average * Double(max(daysInMonth - dayOfMonth, 0)), average > 0 ? cost(0) / average : nil)
    }

    /// The share of tokens spent by sub-agents in 30 days, over the AIs that report them; nil when none does.
    static func subagentShare(_ ps: [Provider]) -> Double? {
        let s = ps.compactMap(\.localSpend).filter { ($0.sidechainTokens ?? 0) > 0 }
        let total = s.map { tokenCount($0.monthTokens) }.reduce(0, add)
        guard total > 0 else { return nil }
        return min(Double(s.map { tokenCount($0.sidechainTokens ?? 0) }.reduce(0, add)) / Double(total), 1)
    }

    /// This week's models across every AI (same name merged), most spent first.
    static func topModels(_ ps: [Provider], limit: Int = 4) -> [(name: String, cost: Double, tokens: Int)] {
        var merged: [String: (cost: Double, tokens: Int)] = [:]
        for m in ps.compactMap(\.localSpend).flatMap({ $0.models ?? [] }) {
            let old = merged[m.model] ?? (0, 0)
            merged[m.model] = (old.cost + money(m.weekCostUSD), add(old.tokens, tokenCount(m.weekTokens)))
        }
        return merged.filter { $0.value.tokens > 0 }
            .map { (name: $0.key, cost: $0.value.cost, tokens: $0.value.tokens) }
            .sorted { $0.cost != $1.cost ? $0.cost > $1.cost : $0.name < $1.name }
            .prefix(limit).map { $0 }
    }

    /// "36 分" / "5 小時" / "3 天": a time span that cannot be misread as a clock time.
    static func span(_ seconds: TimeInterval) -> String {
        let s = max(0, whole(seconds))
        return s < 3600 ? String(localized: "\(max(1, s / 60)) 分") : s < 86_400 ? String(localized: "\(s / 3600) 小時") : String(localized: "\(String(s / 86_400)) 天")
    }

    /// "5,652 萬" / "3.1 億" / "8,200": tokens the way they are read in Chinese; "56.5M" in English.
    static func tokens(_ n: Int, chinese: Bool = AppLanguage.showsChinese) -> String {
        guard chinese else {
            return n.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)).locale(Locale(identifier: "en_US")))
        }
        if n >= 100_000_000 { return String(format: "%.1f 億", Double(n) / 100_000_000) }
        if n >= 10_000 { return "\((n / 10_000).formatted()) 萬" }
        return n.formatted()
    }

    /// "$38.20" / "$1,204".
    static func cost(_ usd: Double) -> String {
        let usd = money(usd)
        return usd >= 1000 ? "$" + whole(usd.rounded()).formatted() : String(format: "$%.2f", usd)
    }
}
