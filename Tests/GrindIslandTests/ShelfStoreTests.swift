import SwiftUI
import XCTest
@testable import GrindIsland

final class ShelfStoreTests: XCTestCase {
    var dir: URL!
    var defaults: UserDefaults!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("shelf-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: "shelf-test-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func file(_ name: String) -> URL {
        let u = dir.appendingPathComponent(name); try? Data("x".utf8).write(to: u); return u
    }

    func testAddKeepsOnlyExistingFilesNewestFirstWithoutDuplicates() {
        let s = ShelfStore(defaults: defaults)
        let a = file("a.txt"), b = file("b.txt")
        s.add([a, URL(string: "https://example.com/x")!, dir.appendingPathComponent("missing.txt")])
        s.add([b, a])
        XCTAssertEqual(s.items.map(\.name), ["b.txt", "a.txt"])
        XCTAssertEqual(ShelfStore(defaults: defaults).items.count, 2, "persisted")
    }

    func testOldOrDeletedFilesArePruned() {
        let a = file("a.txt"), b = file("b.txt")
        let now = Date()
        let items = [ShelfStore.Item(path: a.path, added: now.addingTimeInterval(-25 * 3600)),
                     ShelfStore.Item(path: b.path, added: now)]
        try? FileManager.default.removeItem(at: b)
        XCTAssertTrue(ShelfStore.pruned(items, now: now).isEmpty)
    }

    func testAClearedShelfComesBackWithUndo() {
        let s = ShelfStore(defaults: defaults)
        s.add([file("a.txt")])
        s.clear()
        XCTAssertTrue(s.items.isEmpty)
        XCTAssertTrue(ShelfStore(defaults: defaults).items.isEmpty)
        s.add([file("b.txt")])
        s.undoClear()
        XCTAssertEqual(s.items.map(\.name), ["b.txt", "a.txt"])
        XCTAssertEqual(ShelfStore(defaults: defaults).items.map(\.name), ["b.txt", "a.txt"], "persisted")
        XCTAssertTrue(s.cleared.isEmpty)

        s.clear(undoFor: 0.05)
        let over = expectation(description: "the offer ends")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { over.fulfill() }
        wait(for: [over], timeout: 5)
        XCTAssertTrue(s.cleared.isEmpty)
    }

    func testClearingTheSameFilesAgainGetsItsOwnUndoTime() {
        let s = ShelfStore(defaults: defaults)
        s.add([file("a.txt")])
        s.clear(undoFor: 0.1)
        s.undoClear()
        s.clear(undoFor: 60)
        let first = expectation(description: "the first offer's time is over")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { first.fulfill() }
        wait(for: [first], timeout: 5)
        XCTAssertEqual(s.cleared.map(\.name), ["a.txt"])
    }

    func testClearingTwiceBringsBothBack() {
        let s = ShelfStore(defaults: defaults)
        s.add([file("a.txt"), file("b.txt")])
        s.clear(undoFor: 60)
        s.add([file("b.txt"), file("c.txt")])
        s.clear(undoFor: 60)
        XCTAssertEqual(s.cleared.map(\.name), ["b.txt", "c.txt", "a.txt"], "b.txt once")
        s.undoClear()
        XCTAssertEqual(s.items.map(\.name), ["b.txt", "c.txt", "a.txt"])
    }

    func testFilesOnADisconnectedDiskStay() {
        let now = Date()
        let items = ["/Volumes/Demo/a.txt", "/Volumes/Other/b.txt", "/Users/demo/c.txt"].map { ShelfStore.Item(path: $0, added: now) }
        let kept = ShelfStore.pruned(items, now: now) { $0 == "/Volumes/Other" }   // connected, but the file is gone
        XCTAssertEqual(kept.map(\.name), ["a.txt"])
        XCTAssertTrue(ShelfStore.pruned(items, now: now.addingTimeInterval(25 * 3600)) { _ in false }.isEmpty, "a day at most")
    }

    /// Real clicks: the offer is there whether the shelf is empty or got a new file meanwhile.
    func testUndoIsOfferedAlsoAfterAddingAFile() throws {
        let s = ShelfStore(defaults: defaults)
        s.add([file("a.txt")])
        s.clear(undoFor: 60)
        s.add([file("b.txt")])
        let host = NSHostingView(rootView: ShelfView(shelf: s).frame(width: 572, height: 100))
        host.frame = NSRect(x: 0, y: 0, width: 572, height: 100)
        let w = NSPanel(contentRect: host.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = host
        w.alphaValue = 0   // never seen, but only a window that is "on screen" gets clicks
        w.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        w.orderFrontRegardless()
        defer { w.orderOut(nil); w.contentView = nil }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        // Along the row's middle, leftwards from the side column (its own buttons take the last 60 points).
        for x in stride(from: 508.0, to: 400.0, by: -8) where !s.cleared.isEmpty {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                w.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 50), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                             windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(Set(s.items.map(\.name)), ["a.txt", "b.txt"])
    }
}

final class TaildropTests: XCTestCase {
    func testParsesTargetsAndRejectsUnsafeOnes() {
        let out = "100.64.0.2\tdemo-laptop\tmacOS\n100.64.0.3\tdemo-phone\n--evil\tx\nbad line\n100.64.0.4;rm\tx\n"
        XCTAssertEqual(Taildrop.parseTargets(out).map(\.name), ["demo-laptop", "demo-phone"])
        XCTAssertTrue(Taildrop.isSafeTarget("fd7a:115c:a1e0::1"))
        XCTAssertFalse(Taildrop.isSafeTarget("a b"))
        XCTAssertFalse(Taildrop.isSafeTarget("-h"))
    }
}
