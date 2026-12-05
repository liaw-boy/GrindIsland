import XCTest
@testable import GrindIsland

final class SwipeSkipTests: XCTestCase {
    private func swipe(_ steps: [(CGFloat, CGFloat)]) -> SwipeSkip.Action? {
        var s = SwipeSkip()
        s.begin()
        for (x, y) in steps { s.add(fingerDX: x, fingerDY: y) }
        return s.end()
    }

    func testSwipeLeftIsNext() { XCTAssertEqual(swipe([(-20, 0), (-25, 2)]), .next) }
    func testSwipeRightIsPrevious() { XCTAssertEqual(swipe([(30, 1), (15, 0)]), .previous) }
    func testShortSwipeDoesNothing() { XCTAssertNil(swipe([(-20, 0), (-10, 0)])) }
    func testMostlyVerticalDoesNothing() { XCTAssertNil(swipe([(-50, 40)])) }
    func testBackAndForthCancels() { XCTAssertNil(swipe([(-50, 0), (45, 0)])) }
    func testBeginResets() {
        var s = SwipeSkip()
        s.add(fingerDX: -100, fingerDY: 0)
        s.begin()
        XCTAssertNil(s.end())
    }
}

/// Swiping through the open island: tabs in display order, the 額度 tab's sides in between.
final class IslandPagingTests: XCTestCase {
    // Display order as in NotchRootView.tabs; 7 = 額度 with three sides.
    let order = [0, 2, 6, 7, 3, 4, 5]

    private func go(_ tab: Int, _ side: Int, _ next: Bool, sides: Int = 3) -> [Int]? {
        IslandPaging.target(order: order, tab: tab, side: side, pagedTab: 7, sides: sides, next: next).map { [$0.tab, $0.side] }
    }

    func testPlainTabsFollowDisplayOrder() {
        XCTAssertEqual(go(0, 0, true), [2, 0])
        XCTAssertEqual(go(2, 0, false), [0, 0])
        XCTAssertEqual(go(5, 0, true), [0, 0], "past the last tab: back to the first")
        XCTAssertEqual(go(0, 0, false), [5, 0], "before the first tab: the last")
    }

    func testQuotaSidesComeBetweenTabs() {
        XCTAssertEqual(go(6, 0, true), [7, 0], "into 額度 from the left: first side")
        XCTAssertEqual(go(7, 0, true), [7, 1])
        XCTAssertEqual(go(7, 1, true), [7, 2])
        XCTAssertEqual(go(7, 2, true), [3, 0], "past 時段: next tab")
        XCTAssertEqual(go(3, 0, false), [7, 2], "back into 額度 from the right: last side")
        XCTAssertEqual(go(7, 1, false), [7, 0])
        XCTAssertEqual(go(7, 0, false), [6, 0], "before 額度: previous tab")
    }

    func testQuotaWithOneSideIsAPlainTab() {
        XCTAssertEqual(go(7, 0, true, sides: 1), [3, 0])
        XCTAssertEqual(go(3, 0, false, sides: 1), [7, 0])
    }

    func testOnlyOneTabDoesNotMove() {
        XCTAssertNil(IslandPaging.target(order: [0], tab: 0, side: 0, pagedTab: 7, sides: 3, next: true))
        XCTAssertEqual(IslandPaging.target(order: [7], tab: 7, side: 0, pagedTab: 7, sides: 3, next: true).map { [$0.tab, $0.side] }, [7, 1])
        XCTAssertNil(IslandPaging.target(order: [7], tab: 7, side: 2, pagedTab: 7, sides: 3, next: true), "only 額度 shown: its sides stop at the ends")
    }

    func testHiddenTabsAreSkipped() {
        let shown = [0, 7, 5]   // the others turned off in settings
        XCTAssertEqual(IslandPaging.target(order: shown, tab: 0, side: 0, pagedTab: 7, sides: 3, next: true).map { [$0.tab, $0.side] }, [7, 0])
        XCTAssertEqual(IslandPaging.target(order: shown, tab: 5, side: 0, pagedTab: 7, sides: 3, next: false).map { [$0.tab, $0.side] }, [7, 2])
        XCTAssertEqual(IslandPaging.target(order: shown, tab: 2, side: 0, pagedTab: 7, sides: 3, next: true).map { [$0.tab, $0.side] }, [0, 0],
                       "on a hidden tab (opened from a notice): go to the first tab shown")
        XCTAssertNil(IslandPaging.target(order: [], tab: 2, side: 0, pagedTab: 7, sides: 3, next: true))
        XCTAssertEqual(IslandPaging.target(order: [5, 0, 7], tab: 0, side: 0, pagedTab: 7, sides: 3, next: false).map { [$0.tab, $0.side] }, [5, 0])
        XCTAssertEqual(IslandPaging.target(order: [0, 5, 7], tab: 0, side: 0, pagedTab: 7, sides: 3, next: false).map { [$0.tab, $0.side] }, [7, 2],
                       "wrapping back onto 額度: its last side")
    }
}
