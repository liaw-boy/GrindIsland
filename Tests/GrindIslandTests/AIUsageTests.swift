import XCTest
@testable import GrindIsland

final class AIUsageTests: XCTestCase {
    // Made-up numbers in UsageView's shape (dates: seconds since 2001, extra keys ignored).
    private let sample = """
    [{"provider":"claude","planName":"Pro","fetchedAt":800000000,"lines":[
        {"id":"five_hour","label":"5H","kind":"session","usedPercent":42,"resetsAt":800003600,"periodSeconds":18000}],
      "localSpend":{"todayCostUSD":1.5,"weekCostUSD":10,"monthCostUSD":30,"todayTokens":20000,"weekTokens":100000,
                    "monthTokens":300000,"models":[],"projects":[]}},
     {"provider":"opencode","fetchedAt":800000100,"lines":[],
      "localSpend":{"todayCostUSD":0.5,"weekCostUSD":2,"monthCostUSD":4,"todayTokens":5000,"weekTokens":9000,"monthTokens":12000}}]
    """

    func testParse() {
        let ps = AIUsage.parse(Data(sample.utf8))
        XCTAssertEqual(ps.map(\.provider), ["claude", "opencode"])
        XCTAssertEqual(ps[0].lines.first?.usedPercent, 42)
        XCTAssertEqual(ps[0].lines.first?.resetsAt, Date(timeIntervalSinceReferenceDate: 800003600))
        XCTAssertEqual(ps[1].planName, nil)
        XCTAssertEqual(AIUsage.parse(Data("{}".utf8)), [], "not the expected shape: nothing")
    }

    func testOnlyTracked() {
        let ps = AIUsage.parse(Data(sample.utf8))
        XCTAssertEqual(AIUsage.tracked(ps, ids: ["claude", "antigravity"]).map(\.provider), ["claude"])
        XCTAssertEqual(AIUsage.tracked(ps, ids: nil).count, 2, "no list saved: UsageView tracks everything")
        XCTAssertEqual(AIUsage.tracked(ps, ids: []), [])
    }

    func testRunsOut() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let fiveH: Double = 18_000
        // 2 h into a 5 h window at 60%: 100% in another 1 h 20 m, before the reset 3 h away.
        let out = AIUsage.runsOut(used: 60, resetsAt: now.addingTimeInterval(3 * 3600), period: fiveH, now: now)
        XCTAssertEqual(out?.timeIntervalSince(now) ?? -1, 4800, accuracy: 1)
        XCTAssertNil(AIUsage.runsOut(used: 20, resetsAt: now.addingTimeInterval(3 * 3600), period: fiveH, now: now), "lasts past the reset")
        XCTAssertNil(AIUsage.runsOut(used: 30, resetsAt: now.addingTimeInterval(fiveH - 600), period: fiveH, now: now), "too early in the window")
        XCTAssertNil(AIUsage.runsOut(used: 3, resetsAt: now.addingTimeInterval(3600), period: fiveH, now: now), "too little use to tell")
        XCTAssertNil(AIUsage.runsOut(used: 50, resetsAt: nil, period: fiveH, now: now))
        XCTAssertEqual(AIUsage.span(2160), "36 分")
        XCTAssertEqual(AIUsage.span(5 * 3600 + 59), "5 小時")
        XCTAssertEqual(AIUsage.span(3 * 86_400), "3 天")
    }

    func testDailyAndModels() {
        let json = """
        [{"provider":"a","fetchedAt":0,"lines":[],"localSpend":{"todayCostUSD":0,"weekCostUSD":0,"monthCostUSD":0,
          "todayTokens":0,"weekTokens":0,"monthTokens":0,
          "dailyHistory":[{"date":"2030-01-10","tokens":5,"costUSD":2},{"date":"2030-01-08","tokens":5,"costUSD":1}],
          "models":[{"model":"M1","todayCostUSD":0,"weekCostUSD":3,"monthCostUSD":3,"todayTokens":0,"weekTokens":30,"monthTokens":30}]}},
         {"provider":"b","fetchedAt":0,"lines":[],"localSpend":{"todayCostUSD":0,"weekCostUSD":0,"monthCostUSD":0,
          "todayTokens":0,"weekTokens":0,"monthTokens":0,
          "dailyHistory":[{"date":"2030-01-10","tokens":1,"costUSD":0.5}],
          "models":[{"model":"M1","todayCostUSD":0,"weekCostUSD":1,"monthCostUSD":1,"todayTokens":0,"weekTokens":10,"monthTokens":10},
                    {"model":"M2","todayCostUSD":0,"weekCostUSD":5,"monthCostUSD":5,"todayTokens":0,"weekTokens":5,"monthTokens":5},
                    {"model":"Idle","todayCostUSD":0,"weekCostUSD":0,"monthCostUSD":9,"todayTokens":0,"weekTokens":0,"monthTokens":9}]}}]
        """
        let ps = AIUsage.parse(Data(json.utf8))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let today = cal.date(from: DateComponents(year: 2030, month: 1, day: 10, hour: 15))!
        let days = AIUsage.daily(ps, days: 3, today: today, calendar: cal)
        XCTAssertEqual(days.map(\.cost), [1, 0, 2.5], "oldest first, empty day 0, both AIs summed")
        XCTAssertEqual(days[2].parts.map(\.provider), ["a", "b"], "per AI, in card order")
        XCTAssertEqual(days[2].parts.map(\.cost), [2, 0.5])
        XCTAssertEqual(days[0].parts.map(\.provider), ["a"], "an AI that spent nothing that day has no part")
        XCTAssertTrue(days[1].parts.isEmpty)
        let top = AIUsage.topModels(ps)
        XCTAssertEqual(top.map(\.name), ["M2", "M1"], "merged by name, most spent first, none unused this week")
        XCTAssertEqual(top.last?.tokens, 40)
    }

    func testTotalsAndFormats() {
        let t = AIUsage.totals(AIUsage.parse(Data(sample.utf8)))
        XCTAssertEqual(t.today, AIUsage.Totals(cost: 2, tokens: 25000))
        XCTAssertEqual(t.month.tokens, 312000)
        XCTAssertEqual(AIUsage.tokens(8200), "8,200")
        XCTAssertEqual(AIUsage.tokens(12_345_678), "1,234 萬")
        XCTAssertEqual(AIUsage.tokens(250_000_000), "2.5 億")
        XCTAssertEqual(AIUsage.cost(12.5), "$12.50")
        XCTAssertEqual(AIUsage.cost(2345.6), "$2,346")
        XCTAssertEqual(AIUsage.name("antigravity"), "Antigravity")
        XCTAssertEqual(AIUsage.name("gemini"), "Gemini")
    }
}

/// Files written by another app may hold anything: absurd numbers must not crash the page.
final class AIUsageExtremeTests: XCTestCase {
    func testAbsurdNumbersDoNotTrap() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let far = Date(timeIntervalSinceReferenceDate: 1e300)
        XCTAssertEqual(ClaudeQuota.shortReset(far, now: now), "\(Int(1e15) / 86_400) 天")
        XCTAssertFalse(ClaudeQuota.resetText(far, now: now).isEmpty)
        let r = ClaudeQuota.Reading(fiveHour: nil, sevenDay: nil, writtenAt: Date(timeIntervalSinceReferenceDate: -1e300))
        XCTAssertFalse(ClaudeQuota.statusText(r, now: now).isEmpty)
        XCTAssertEqual(AIUsage.span(.infinity), "1 分")
        XCTAssertEqual(AIUsage.cost(1e300), "$1,000,000,000,000")
        XCTAssertEqual(AIUsage.cost(-.infinity), "$0.00")
        XCTAssertNil(AIUsage.runsOut(used: 50, resetsAt: far, period: 1e300, now: now))

        let json = """
        [{"provider":"a","fetchedAt":0,"lines":[],"localSpend":{"todayCostUSD":1e300,"weekCostUSD":1e308,"monthCostUSD":1e308,
          "todayTokens":9223372036854775807,"weekTokens":9223372036854775807,"monthTokens":-5,
          "models":[{"model":"M","todayCostUSD":0,"weekCostUSD":1e308,"monthCostUSD":0,"todayTokens":0,
                     "weekTokens":9223372036854775807,"monthTokens":0}],
          "dailyHistory":[{"date":"2030-01-01","tokens":1,"costUSD":1e308}]}},
         {"provider":"b","fetchedAt":0,"lines":[],"localSpend":{"todayCostUSD":1e308,"weekCostUSD":0,"monthCostUSD":0,
          "todayTokens":9223372036854775807,"weekTokens":0,"monthTokens":0,
          "models":[{"model":"M","todayCostUSD":0,"weekCostUSD":1e308,"monthCostUSD":0,"todayTokens":0,
                     "weekTokens":9223372036854775807,"monthTokens":0}]}}]
        """
        let ps = AIUsage.parse(Data(json.utf8))
        XCTAssertEqual(ps.count, 2)
        let t = AIUsage.totals(ps)
        XCTAssertEqual(t.today.tokens, 2 * AIUsage.tokenCount(.max), "capped, no overflow")
        XCTAssertEqual(t.month.tokens, 0, "negative counts as 0")
        XCTAssertTrue(t.week.cost.isFinite)
        XCTAssertEqual(AIUsage.topModels(ps).first?.tokens, 2 * AIUsage.tokenCount(.max))
        XCTAssertEqual(AIUsage.tokenCount(.max), 1_000_000_000_000_000)
        XCTAssertEqual(AIUsage.add(.max, 1), .max, "saturates instead of trapping")

        // The same model 10,000 times: the sum stops at Int.max instead of overflowing.
        let model = #"{"model":"M","todayCostUSD":0,"weekCostUSD":1,"monthCostUSD":0,"todayTokens":0,"weekTokens":9223372036854775807,"monthTokens":0}"#
        let many = #"[{"provider":"a","fetchedAt":0,"lines":[],"localSpend":{"todayCostUSD":0,"weekCostUSD":0,"monthCostUSD":0,"todayTokens":0,"weekTokens":0,"monthTokens":0,"models":["#
            + Array(repeating: model, count: 10_000).joined(separator: ",") + "]}}]"
        XCTAssertEqual(AIUsage.topModels(AIUsage.parse(Data(many.utf8))).first?.tokens, .max)
    }

    // MARK: Which limits fit in a card

    private func line(_ id: String, _ used: Double, resetsIn: Double? = 3600, period: Double? = nil, now: Date) -> AIUsage.Line {
        AIUsage.Line(id: id, label: id, usedPercent: used, resetsAt: resetsIn.map { now.addingTimeInterval($0) }, periodSeconds: period)
    }

    func testCardLinesAllFit() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let ls = (1...4).map { line("l\($0)", 10, now: now) }
        let r = AIUsage.cardLines(ls, limit: 4, now: now)
        XCTAssertEqual(r.shown, ls)
        XCTAssertEqual(r.hidden, [])
    }

    func testCardLinesFoldsTheRestInOrder() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let ls = (1...6).map { line("l\($0)", 10, now: now) }
        let r = AIUsage.cardLines(ls, limit: 4, now: now)
        XCTAssertEqual(r.shown.map(\.id), ["l1", "l2", "l3"], "one row goes to 「另 N 項」")
        XCTAssertEqual(r.hidden.map(\.id), ["l4", "l5", "l6"])
    }

    func testCardLinesKeepsUrgentOnesInOriginalOrder() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let fiveH: Double = 18_000
        let ls = [line("a", 10, now: now), line("b", 10, now: now), line("c", 10, now: now), line("d", 10, now: now),
                  line("hot", 85, now: now),
                  // 2 h into 5 h at 60%: runs out before the reset.
                  line("pace", 60, resetsIn: 3 * 3600, period: fiveH, now: now)]
        let r = AIUsage.cardLines(ls, limit: 4, now: now)
        XCTAssertEqual(r.shown.map(\.id), ["a", "hot", "pace"])
        XCTAssertEqual(r.hidden.map(\.id), ["b", "c", "d"])
    }

    func testCardLinesFoldsTheLeastFullOfTheUrgentOnes() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let ls = [line("a", 20, now: now), line("b", 85, now: now), line("c", 82, now: now), line("d", 91, now: now), line("e", 88, now: now)]
        let r = AIUsage.cardLines(ls, limit: 4, now: now)
        XCTAssertEqual(r.shown.map(\.id), ["b", "d", "e"], "88% must not hide behind 82%; file order is kept")
        XCTAssertEqual(r.hidden.map(\.id), ["a", "c"])
    }

    func testCardLinesIgnoresWindowsThatAlreadyReset() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        // 95% but the reset has passed: the card shows it as 0%, so it is not urgent.
        let ls = [line("a", 10, now: now), line("b", 10, now: now), line("c", 10, now: now), line("old", 95, resetsIn: -60, now: now), line("e", 10, now: now)]
        XCTAssertEqual(AIUsage.cardLines(ls, limit: 4, now: now).shown.map(\.id), ["a", "b", "c"])
    }

    func testCardLinesOddLimits() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let ls = (1...3).map { line("l\($0)", 10, now: now) }
        XCTAssertEqual(AIUsage.cardLines(ls, limit: 1, now: now).shown, [], "only room for 「另 N 項」")
        XCTAssertEqual(AIUsage.cardLines(ls, limit: 1, now: now).hidden.count, 3)
        XCTAssertEqual(AIUsage.cardLines(ls, limit: 0, now: now).hidden.count, 3)
        XCTAssertEqual(AIUsage.cardLines([], limit: 4, now: now).shown, [])
    }

    func testCardLinesUsesTheRoundedPercentTheCardShows() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        // 79.6% shows as an orange 80%: it must not fold away.
        let ls = [line("a", 10, now: now), line("b", 10, now: now), line("c", 10, now: now), line("d", 10, now: now), line("edge", 79.6, now: now)]
        XCTAssertEqual(AIUsage.cardLines(ls, limit: 4, now: now).shown.map(\.id), ["a", "b", "edge"])
        XCTAssertEqual(AIUsage.shownPercent(line("x", 79.6, now: now), now: now), 80)
        XCTAssertEqual(AIUsage.shownPercent(line("x", 95, resetsIn: -1, now: now), now: now), 0, "reset already passed")
    }

    // MARK: 用量 extras (made-up numbers)

    private func spendJSON(_ provider: String, daily: [(String, Double)] = [], hourly: [Int]? = nil, requests: [Int]? = nil,
                           anchor: String? = nil, sidechain: Int? = nil, monthTokens: Int = 0, weekCost: Double = 0) -> String {
        let d = daily.map { #"{"date":"\#($0.0)","tokens":1,"costUSD":\#($0.1)}"# }.joined(separator: ",")
        var extra = ""
        if let h = hourly { extra += #","hourlyTokens":[\#(h.map(String.init).joined(separator: ","))]"# }
        if let r = requests { extra += #","hourlyRequests":[\#(r.map(String.init).joined(separator: ","))]"# }
        if let a = anchor { extra += #","hourlyAnchorDay":"\#(a)""# }
        if let s = sidechain { extra += #","sidechainTokens":\#(s)"# }
        return #"{"provider":"\#(provider)","fetchedAt":0,"lines":[],"localSpend":{"todayCostUSD":0,"weekCostUSD":\#(weekCost),"monthCostUSD":0,"todayTokens":0,"weekTokens":0,"monthTokens":\#(monthTokens),"dailyHistory":[\#(d)]\#(extra)}}"#
    }

    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    func testHourlyGridShiftedToTodayAndSummed() {
        var a = [Int](repeating: 0, count: 168); a[6 * 24 + 9] = 5   // anchor day, 09:00
        var b = [Int](repeating: 0, count: 168); b[6 * 24 + 9] = 2; b[0] = 7
        let ps = AIUsage.parse(Data(("[" + spendJSON("a", hourly: a, requests: a, anchor: "2030-01-09") + ","
                                     + spendJSON("b", hourly: b, anchor: "2030-01-10") + "]").utf8))
        let now = utc.date(from: DateComponents(year: 2030, month: 1, day: 10, hour: 12))!
        let g = AIUsage.hourly(ps, now: now, calendar: utc)
        XCTAssertEqual(g.tokens.count, 168)
        XCTAssertEqual(g.tokens[5 * 24 + 9], 5, "a's anchor was yesterday: moved up one row")
        XCTAssertEqual(g.tokens[6 * 24 + 9], 2)
        XCTAssertEqual(g.tokens[0], 7)
        XCTAssertEqual(g.requests.reduce(0, +), 5, "b has no request grid")
        let bad = AIUsage.parse(Data(("[" + spendJSON("a", hourly: [1, 2, 3], anchor: "2030-01-10") + "]").utf8))
        XCTAssertEqual(AIUsage.hourly(bad, now: now, calendar: utc).tokens.reduce(0, +), 0, "not 7×24: ignored")
        let future = AIUsage.parse(Data(("[" + spendJSON("a", hourly: a, anchor: "2030-02-01") + "]").utf8))
        XCTAssertEqual(AIUsage.hourly(future, now: now, calendar: utc).tokens.reduce(0, +), 0, "anchor after today: ignored")
    }

    func testBusiestHour() {
        var g = [Int](repeating: 0, count: 168); g[3 * 24 + 14] = 9; g[6 * 24 + 1] = 4
        XCTAssertEqual(AIUsage.busiest(g).map { [$0.day, $0.hour] }, [3, 14])
        XCTAssertNil(AIUsage.busiest([Int](repeating: 0, count: 168)))
    }

    func testMonthProjection() {
        // Jan 2030 (31 days), today the 10th: 1st…9th at $10/day plus $4 so far today.
        let days = (1...9).map { (String(format: "2030-01-%02d", $0), 10.0) } + [("2030-01-10", 4.0), ("2029-12-31", 99.0)]
        let ps = AIUsage.parse(Data(("[" + spendJSON("a", daily: days) + "]").utf8))
        let now = utc.date(from: DateComponents(year: 2030, month: 1, day: 10, hour: 12))!
        let p = AIUsage.monthOutlook(ps, now: now, calendar: utc)
        XCTAssertEqual(p?.monthToDate ?? -1, 94, accuracy: 0.001, "last month's day left out")
        XCTAssertEqual(p?.projected ?? -1, 94 + 10 * 21, accuracy: 0.001, "plus the last 7 full days' average for the 21 days left")
        XCTAssertEqual(p?.todayVsAverage ?? -1, 0.4, accuracy: 0.001)
        XCTAssertNil(AIUsage.monthOutlook([], now: now, calendar: utc))
    }

    func testMonthProjectionWithoutHistoryHasNoRatio() {
        let ps = AIUsage.parse(Data(("[" + spendJSON("a", daily: [("2030-01-10", 4.0)]) + "]").utf8))
        let now = utc.date(from: DateComponents(year: 2030, month: 1, day: 10, hour: 12))!
        let p = AIUsage.monthOutlook(ps, now: now, calendar: utc)
        XCTAssertNil(p?.todayVsAverage, "no earlier days to compare with")
        XCTAssertEqual(p?.projected ?? -1, 4, accuracy: 0.001)
    }

    func testSubagentShare() {
        let ps = AIUsage.parse(Data(("[" + spendJSON("claude", sidechain: 300, monthTokens: 1000) + ","
                                     + spendJSON("other", monthTokens: 9000) + "]").utf8))
        XCTAssertEqual(AIUsage.subagentShare(ps) ?? -1, 0.3, accuracy: 0.001, "only AIs that report sub-agents")
        XCTAssertNil(AIUsage.subagentShare(AIUsage.parse(Data(("[" + spendJSON("other", monthTokens: 9000) + "]").utf8))))
        XCTAssertEqual(AIUsage.subagentShare(AIUsage.parse(Data(("[" + spendJSON("c", sidechain: 5000, monthTokens: 10) + "]").utf8))), 1, "clamped")
    }
}
