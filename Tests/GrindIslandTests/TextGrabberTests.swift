import AppKit
import XCTest
@testable import GrindIsland

final class TextGrabberTests: XCTestCase {
    /// Renders made-up text into an image and reads it back with the same recognizer the button uses.
    private func image(_ text: String) -> CGImage {
        let size = NSSize(width: 520, height: 90)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
        (text as NSString).draw(at: NSPoint(x: 16, y: 26), withAttributes: [.font: NSFont.systemFont(ofSize: 34), .foregroundColor: NSColor.black])
        img.unlockFocus()
        return img.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }

    func testReadsEnglishAndChinese() {
        XCTAssertTrue(TextGrabber.recognize(image("Hello Island 2026")).contains("Hello Island 2026"))
        XCTAssertTrue(TextGrabber.recognize(image("今天天氣很好")).contains("天氣"))
    }

    func testBlankImageHasNoText() {
        XCTAssertEqual(TextGrabber.recognize(image("")), "")
    }

    func testOnlyItsOwnLeftoverPicturesAreRemoved() throws {
        let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent("grabber-\(UUID().uuidString)")
        let id = UUID().uuidString, kept = ["grindisland-text-.png", "grindisland-text-notes.png", "grindisland-text-\(id).pdf", "my-grindisland-text-\(id).png"]
        let folder = "grindisland-text-\(UUID().uuidString).png"
        try fm.createDirectory(at: dir.appendingPathComponent(folder), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        for name in kept + ["grindisland-text-\(id).png"] { try Data([1]).write(to: dir.appendingPathComponent(name)) }
        TextGrabber.removeLeftovers(in: dir)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: dir.path)), Set(kept + [folder]))
    }

    func testNotice() {
        XCTAssertEqual(TextGrabber.notice(for: "").tint, .orange)
        let n = TextGrabber.notice(for: "line one\nline two")
        XCTAssertEqual(n.detail, "line one line two")
        XCTAssertEqual(n.trailing, "17 字")
    }
}
