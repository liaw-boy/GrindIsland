import SwiftUI

/// Claude Code token use, from its local transcripts: today, the last 14 days, busiest projects and models.
struct UsageView: View {
    @ObservedObject private var stats = UsageStats.shared
    /// Which page shows; the bar below the view names it and has the dots.
    @Binding var page: Int
    @EnvironmentObject private var geom: NotchGeometry
    private let tint = Color(red: 0.85, green: 0.62, blue: 0.45)

    static let pages = ["總覽", "Token 組成", "時段", "專案與模型"]

    var body: some View {
        let s = stats.summary
        // All pages side by side, moved by offset and clipped: swipes (`.islandSwipe`) or the dots below change page.
        GeometryReader { g in
            let w = g.size.width.rounded(.down)   // whole points: a fractional page width let a sliver of the next page show
            HStack(alignment: .top, spacing: 0) {
                ForEach(Self.pages.indices, id: \.self) { i in
                    Group {
                        switch i {
                        case 0: overview(s)
                        case 1: split(s)
                        case 2: heat(s)
                        default: ranking(s)
                        }
                    }
                    .padding(.top, 6)
                    .frame(width: w, height: g.size.height, alignment: .top)
                    .clipped()   // each page draws only inside itself
                }
            }
            .offset(x: -CGFloat(page) * w)
        }
        .clipped()
        .padding(.bottom, 8)   // a gap above the bar below
        .animation(.snappy(duration: 0.35), value: page)
        .onReceive(NotificationCenter.default.publisher(for: .islandSwipe)) { n in
            guard (n.object as AnyObject?) === geom, let next = n.userInfo?["next"] as? Bool else { return }
            page = min(max(page + (next ? 1 : -1), 0), Self.pages.count - 1)
        }
        .onAppear { stats.watch() }
        .onDisappear { stats.unwatch() }
    }

    private func heading(_ t: String) -> some View {
        Text(t).font(.system(size: 9.5, weight: .semibold)).foregroundColor(tint)
    }

    private func overview(_ s: UsageStats.Summary) -> some View {
        HStack(alignment: .top, spacing: 14) {
            // Today
            VStack(alignment: .leading, spacing: 3) {
                heading("今天")
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(UsageStats.short(s.todayTokens)).font(.system(size: 24, weight: .semibold, design: .rounded))
                        .monospacedDigit().foregroundColor(.white).contentTransition(.numericText())
                        .animation(.snappy, value: s.todayTokens)
                    Text("tokens").font(.system(size: 9.5)).foregroundColor(.white.opacity(0.5))
                }
                .lineLimit(1).minimumScaleFactor(0.6)
                Text("輸出 \(UsageStats.short(s.todayOutput))・\(s.todayReplies) 次回覆")
                    .font(.system(size: 9.5)).monospacedDigit().foregroundColor(.white.opacity(0.55)).lineLimit(1)
                HStack {
                    Text(s.streak > 0 ? "連續 \(s.streak) 天" : "今天還沒用").foregroundColor(.white.opacity(0.55))
                    Spacer()
                    Text("各時段").foregroundColor(.white.opacity(0.35))
                }
                .font(.system(size: 9.5))
                bars(s.hoursToday, highlight: Calendar.current.component(.hour, from: Date()), height: 18)
                    .padding(.top, 1)
            }
            .frame(width: 150, alignment: .leading)

            // Last 14 days
            VStack(alignment: .leading, spacing: 3) {
                heading("近 14 天")
                bars(s.perDay, highlight: s.perDay.count - 1, height: 58)
                HStack {
                    Text("14 天前"); Spacer(); Text("今天")
                }
                .font(.system(size: 8.5)).foregroundColor(.white.opacity(0.35))
            }
            .frame(maxWidth: .infinity)

            // Top projects, last 7 days
            VStack(alignment: .leading, spacing: 3) {
                heading("近 7 天最多")
                rankRows(Array(s.topProjects.prefix(3)))
                if let m = s.topModels.first {
                    Text("主要模型 \(m.name)").font(.system(size: 8.5)).foregroundColor(.white.opacity(0.4)).lineLimit(1)
                        .padding(.top, 2)
                }
                if s.topProjects.isEmpty { emptyNote }
            }
            .frame(width: 150, alignment: .leading)
        }
    }

    private var emptyNote: some View {
        Text(stats.loading ? "讀取中…" : "沒有紀錄").font(.system(size: 9.5)).foregroundColor(.white.opacity(0.45))
    }

    /// What the last 7 days' tokens were spent on, and how much of the prompt came from the cache.
    private func split(_ s: UsageStats.Summary) -> some View {
        let w = s.weekSplit
        let parts: [(String, Int, Color)] = [("輸入", w.input, Color(red: 0.4, green: 0.75, blue: 1)),
                                             ("輸出", w.output, tint),
                                             ("快取寫入", w.cacheWrite, Color(red: 0.75, green: 0.55, blue: 1)),
                                             ("快取讀取", w.cacheRead, Color(red: 0.45, green: 0.85, blue: 0.6))]
        let total = max(1, w.total)
        return HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                heading("近 7 天")
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(UsageStats.short(w.total)).font(.system(size: 24, weight: .semibold, design: .rounded))
                        .monospacedDigit().foregroundColor(.white)
                    Text("tokens").font(.system(size: 9.5)).foregroundColor(.white.opacity(0.5))
                }
                .lineLimit(1).minimumScaleFactor(0.6)
                Text("\(s.weekReplies) 次回覆・日均 \(UsageStats.short(w.total / 7))")
                    .font(.system(size: 9.5)).monospacedDigit().foregroundColor(.white.opacity(0.55)).lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(Int((w.cacheHit * 100).rounded()))%").font(.system(size: 15, weight: .semibold, design: .rounded))
                        .monospacedDigit().foregroundColor(parts[3].2)
                    Text("快取命中").font(.system(size: 9.5)).foregroundColor(.white.opacity(0.55))
                }
                .padding(.top, 4)
            }
            .frame(width: 150, alignment: .leading)

            VStack(alignment: .leading, spacing: 5) {
                heading("組成")
                GeometryReader { g in
                    HStack(spacing: 1.5) {
                        ForEach(parts.indices.filter { parts[$0].1 > 0 }, id: \.self) { i in
                            Rectangle().fill(parts[i].2)
                                .frame(width: max(2, (g.size.width - 6) * CGFloat(parts[i].1) / CGFloat(total)))
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 8)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())], alignment: .leading, spacing: 3) {
                    ForEach(parts.indices, id: \.self) { i in
                        HStack(spacing: 5) {
                            Circle().fill(parts[i].2).frame(width: 6, height: 6)
                            Text(parts[i].0).foregroundColor(.white.opacity(0.75))
                            Spacer(minLength: 4)
                            Text(UsageStats.short(parts[i].1)).monospacedDigit().foregroundColor(.white.opacity(0.9))
                            Text("\(Int((Double(parts[i].1) / Double(total) * 100).rounded()))%").monospacedDigit()
                                .foregroundColor(.white.opacity(0.45)).frame(width: 30, alignment: .trailing)
                        }
                        .font(.system(size: 9.5)).lineLimit(1)
                    }
                }
                // Per reply, and the busiest day of the last 14.
                let replies = max(1, s.weekReplies)
                let peak = s.perDay.enumerated().max { $0.element < $1.element }
                HStack(spacing: 8) {
                    stat("每次回覆", UsageStats.short(w.total / replies))
                    stat("平均輸出", UsageStats.short(w.output / replies))
                    stat("14 天最多", peak.map { p in
                        let day = Calendar.current.date(byAdding: .day, value: p.offset - (s.perDay.count - 1), to: Date()) ?? Date()
                        return "\(Calendar.current.component(.month, from: day))/\(Calendar.current.component(.day, from: day)) \(UsageStats.short(p.element))"
                    } ?? "–")
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(label).font(.system(size: 8.5)).foregroundColor(.white.opacity(0.45)).fixedSize()
            Spacer(minLength: 2)
            Text(value).font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundColor(.white.opacity(0.9)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.055)))
    }

    /// Replies per hour over the last 7 days, one row per day (today at the bottom).
    private func heat(_ s: UsageStats.Summary) -> some View {
        let top = Double(max(1, s.weekHeat.flatMap { $0 }.max() ?? 1))
        let names = ["日", "一", "二", "三", "四", "五", "六"]
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        func dayName(_ d: Int) -> String {
            d == 6 ? "今天" : "週" + names[cal.component(.weekday, from: cal.date(byAdding: .day, value: d - 6, to: today) ?? today) - 1]
        }
        let busiest = s.weekHeat.enumerated().flatMap { d, row in row.enumerated().map { (d, $0.offset, $0.element) } }
            .max { $0.2 < $1.2 }
        let cell = Self.heatCell
        return HStack(alignment: .top, spacing: 20) {
            // Square cells: 7 days by 24 hours.
            VStack(alignment: .leading, spacing: 1.5) {
                ForEach(0..<7, id: \.self) { d in
                    HStack(spacing: 2) {
                        Text(d == 6 ? "今" : String(dayName(d).dropFirst()))
                            .font(.system(size: 8)).foregroundColor(.white.opacity(d == 6 ? 0.8 : 0.4)).frame(width: 14)
                        ForEach(0..<24, id: \.self) { h in
                            let v = s.weekHeat[d][h]
                            RoundedRectangle(cornerRadius: 2)
                                .fill(v == 0 ? Color.white.opacity(0.06) : tint.opacity(0.2 + 0.8 * Double(v) / top))
                                .frame(width: cell, height: cell)
                        }
                    }
                    .frame(height: cell)   // the day letter is taller than a cell: never let it stretch the rows
                }
                HStack(spacing: 0) {
                    Color.clear.frame(width: 16)
                    ForEach([0, 6, 12, 18], id: \.self) { h in
                        Text("\(h)").frame(width: (cell + 2) * 6, alignment: .leading)
                    }
                }
                .font(.system(size: 8)).foregroundColor(.white.opacity(0.35))
            }
            .fixedSize()

            // Today next to the week.
            let peakHour = s.hoursToday.enumerated().max { $0.element < $1.element }
            let avg = s.weekSplit.total / 7
            VStack(alignment: .leading, spacing: 3) {
                heading("今天")
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(UsageStats.short(s.todayTokens)).font(.system(size: 22, weight: .semibold, design: .rounded))
                        .monospacedDigit().foregroundColor(.white)
                    Text("tokens").font(.system(size: 9.5)).foregroundColor(.white.opacity(0.5))
                }
                .lineLimit(1).minimumScaleFactor(0.6)
                Group {
                    Text("\(s.todayReplies) 次回覆" + (peakHour.map { $0.element > 0 ? "・最忙 \($0.offset) 時" : "" } ?? ""))
                    if avg > 0 {
                        let pct = Int((Double(s.todayTokens) / Double(avg) * 100).rounded())
                        Text("是 7 天日均的 \(pct)%（日均 \(UsageStats.short(avg))）")
                    }
                    if let b = busiest, b.2 > 0 {
                        Text("本週最忙：\(dayName(b.0)) \(b.1) 時（\(b.2) 次）")
                    }
                }
                .font(.system(size: 9.5)).monospacedDigit().foregroundColor(.white.opacity(0.55)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Heat-map cell side: as large as the page height allows (7 rows and the hour labels).
    static let heatCell: CGFloat = 10

    /// Busiest projects and models of the last 7 days.
    private func ranking(_ s: UsageStats.Summary) -> some View {
        HStack(alignment: .top, spacing: 22) {
            VStack(alignment: .leading, spacing: 3) {
                heading("專案（近 7 天）")
                rankRows(Array(s.topProjects.prefix(4)))
                if s.topProjects.isEmpty { emptyNote }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                heading("模型")
                let all = max(1, s.topModels.reduce(0) { $0 + $1.tokens })
                rankRows(s.topModels, share: all)
                if let first = s.topProjects.first, s.weekSplit.total > 0 {
                    // How much of the week went to the busiest project.
                    let share = Double(first.tokens) / Double(s.weekSplit.total)
                    HStack(spacing: 3) {
                        Text(first.name).lineLimit(1).truncationMode(.middle).foregroundColor(.white.opacity(0.75))
                        Text("占全部 \(Int((share * 100).rounded()))%").fixedSize().foregroundColor(.white.opacity(0.45))
                    }
                    .font(.system(size: 9.5)).padding(.top, 5)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.1))
                            Capsule().fill(tint).frame(width: max(3, g.size.width * min(share, 1)))
                        }
                    }
                    .frame(height: 6)
                }
            }
            .frame(width: 190, alignment: .leading)
        }
    }

    /// Name, amount and a bar scaled to the first row; `share` adds the percent of that total.
    private func rankRows(_ rows: [(name: String, tokens: Int)], share: Int? = nil) -> some View {
        let top = max(1, rows.first?.tokens ?? 1)
        return ForEach(rows, id: \.name) { p in
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(p.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(UsageStats.short(p.tokens)).monospacedDigit().foregroundColor(.white.opacity(0.5))
                    if let all = share {
                        Text("\(Int((Double(p.tokens) / Double(all) * 100).rounded()))%").monospacedDigit()
                            .foregroundColor(.white.opacity(0.4)).frame(width: 28, alignment: .trailing)
                    }
                }
                .font(.system(size: 9.5)).foregroundColor(.white.opacity(0.85))
                GeometryReader { g in
                    Capsule().fill(tint.opacity(0.75)).frame(width: max(3, g.size.width * CGFloat(p.tokens) / CGFloat(top)))
                }
                .frame(height: 3)
            }
        }
    }

    private func bars(_ values: [Int], highlight: Int, height: CGFloat) -> some View {
        let top = CGFloat(max(1, values.max() ?? 1))
        return HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(values.enumerated()), id: \.offset) { i, v in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(i == highlight ? tint : tint.opacity(0.35))
                    .frame(height: max(2, height * CGFloat(v) / top))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: height, alignment: .bottom)
        .animation(.easeInOut(duration: 0.4), value: values)
    }
}
