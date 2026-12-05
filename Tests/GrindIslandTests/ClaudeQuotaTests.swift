import XCTest
@testable import GrindIsland

final class ClaudeQuotaTests: XCTestCase {
    private let sample = #"{"written_at":1000,"rate_limits":{"five_hour":{"resets_at":5000,"used_percentage":66.4},"seven_day":{"resets_at":90000,"used_percentage":87}}}"#

    func testParse() {
        let r = ClaudeQuota.parse(Data(sample.utf8))
        XCTAssertEqual(r?.fiveHour?.used, 66)
        XCTAssertEqual(r?.sevenDay?.resetsAt, Date(timeIntervalSince1970: 90000))
        XCTAssertNil(ClaudeQuota.parse(Data("{}".utf8)))
        XCTAssertNil(ClaudeQuota.parse(Data("not json".utf8)))
        XCTAssertNil(ClaudeQuota.parse(Data(#"{"rate_limits":{"five_hour":{"used_percentage":"x"}}}"#.utf8)))
    }

    func testResetWindowCountsAsZero() {
        let w = ClaudeQuota.Window(used: 95, resetsAt: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(ClaudeQuota.current(w, now: Date(timeIntervalSince1970: 50)), 95)
        XCTAssertEqual(ClaudeQuota.current(w, now: Date(timeIntervalSince1970: 150)), 0)
    }

    func testNoticeOnlyWhenCrossingAMark() {
        let now = Date(timeIntervalSince1970: 0)
        func r(_ five: Int) -> ClaudeQuota.Reading {
            .init(fiveHour: .init(used: five, resetsAt: Date(timeIntervalSince1970: 3 * 3600 + 900)), sevenDay: nil, writtenAt: now)
        }
        XCTAssertNil(ClaudeQuota.notice(old: r(70), new: r(79), now: now))
        XCTAssertEqual(ClaudeQuota.notice(old: r(79), new: r(80), now: now)?.tint, .orange)
        XCTAssertEqual(ClaudeQuota.notice(old: r(70), new: r(95), now: now)?.tint, .red, "both marks: the higher one")
        XCTAssertNil(ClaudeQuota.notice(old: r(91), new: r(93), now: now))
        XCTAssertEqual(ClaudeQuota.notice(old: r(79), new: r(80), now: now)?.detail, "5 小時已用 80%，3 小時 15 分後重置")
    }
}

final class ClaudeQuotaShortResetTests: XCTestCase {
    func testShortReset() {
        let now = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(ClaudeQuota.shortReset(Date(timeIntervalSince1970: 3 * 3600 + 38 * 60), now: now), "3:38")
        XCTAssertEqual(ClaudeQuota.shortReset(Date(timeIntervalSince1970: 2 * 86_400 + 5), now: now), "2 天")
        XCTAssertEqual(ClaudeQuota.shortReset(Date(timeIntervalSince1970: -10), now: now), "0:00")
    }
}

final class ClaudeQuotaStatusTests: XCTestCase {
    func testStatusText() {
        let now = Date(timeIntervalSince1970: 10_000)
        func r(_ ago: TimeInterval) -> ClaudeQuota.Reading { .init(fiveHour: nil, sevenDay: nil, writtenAt: now.addingTimeInterval(-ago)) }
        XCTAssertTrue(ClaudeQuota.statusText(r(20), now: now).contains("剛剛"))
        XCTAssertTrue(ClaudeQuota.statusText(r(300), now: now).contains("5 分鐘前"))
        XCTAssertTrue(ClaudeQuota.statusText(r(7300), now: now).contains("2 小時前"))
        XCTAssertTrue(ClaudeQuota.statusText(r(200_000), now: now).contains("2 天前"))
    }
}
