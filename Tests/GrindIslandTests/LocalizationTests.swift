import XCTest
@testable import GrindIsland

final class LocalizationTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func english() throws -> [String: String] {
        let data = try Data(contentsOf: root.appendingPathComponent("Support/en.lproj/Localizable.strings"))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
    }

    private func hasChinese(_ s: String) -> Bool { s.range(of: "[\\u3000-\\u9fff\\uff00-\\uffef]", options: .regularExpression) != nil }

    /// Argument types by position: "%@ %lld" and "%2$lld %1$@" are the same; a mismatch would crash or print garbage.
    private func arguments(_ s: String) throws -> [Int: String] {
        let re = try NSRegularExpression(pattern: "%(?:(\\d+)\\$)?(?:[+.\\d]*)(@|lld|g|f)")
        let ns = s.replacingOccurrences(of: "%%", with: "") as NSString
        var out: [Int: String] = [:]
        for (i, m) in re.matches(in: ns as String, range: NSRange(location: 0, length: ns.length)).enumerated() {
            let position = m.range(at: 1).location == NSNotFound ? i + 1 : Int(ns.substring(with: m.range(at: 1)))!
            out[position] = ns.substring(with: m.range(at: 2))
        }
        return out
    }

    func testEnglishTableIsEnglishAndTakesTheSameArguments() throws {
        for (key, value) in try english() {
            XCTAssertFalse(value.isEmpty, key)
            XCTAssertFalse(hasChinese(value), value)
            XCTAssertEqual(try arguments(key), try arguments(value), key)
        }
    }

    /// A name that does not fit its button shrinks, and then the buttons of one row have different text sizes.
    func testControlNamesFitTheirButtons() throws {
        let table = try english()
        let room = ControlsView.tileWidth - 4
        for key in ["全螢幕截圖", "選取截圖", "擷取文字", "螢幕錄影（按鈕）", "準備錄影", "靜音", "已靜音", "睡眠", "鎖定螢幕（按鈕）", "保持喚醒（按鈕）", "喚醒中", "退出磁碟（按鈕）"] {
            for name in [key.replacingOccurrences(of: "（按鈕）", with: ""), try XCTUnwrap(table[key], key)] {
                let width = (name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: ControlsView.tileFont, weight: .semibold)]).width
                XCTAssertLessThanOrEqual(width, room, name)
            }
        }
    }

    func testEverySettingsPageHasEnglish() throws {
        let table = try english()
        for page in SettingsView.Page.allCases { XCTAssertNotNil(table[page.rawValue], page.rawValue) }
    }

    /// The string literals of one line; each `\\(...)` becomes "\u{0}", and literals inside it are listed too.
    private func literals(_ line: String) -> [String] {
        let c = Array(line)
        var i = 0, found: [String] = []
        func string() {   // c[i] is just after the opening quote
            var s = ""
            while i < c.count, c[i] != "\"" {
                guard c[i] == "\\", i + 1 < c.count else { s.append(c[i]); i += 1; continue }
                if c[i + 1] == "(" { i += 2; code(untilParen: true); s.append("\u{0}") }
                else { s.append(c[i + 1] == "n" ? "\n" : c[i + 1]); i += 2 }
            }
            i += 1
            found.append(s)
        }
        func code(untilParen: Bool) {
            var depth = 0
            while i < c.count {
                let ch = c[i]
                if ch == "/", i + 1 < c.count, c[i + 1] == "/" { i = c.count; return }
                i += 1
                if ch == "\"" { string() }
                else if ch == "(" { depth += 1 }
                else if ch == ")" { if untilParen, depth == 0 { return }; depth -= 1 }
            }
        }
        code(untilParen: false)
        return found
    }

    func testLiteralsAreReadThroughInterpolation() {
        XCTAssertEqual(literals(#"f("甲 \(x.joined(separator: "、")) 乙", "丙")  // "丁""#), ["、", "甲 \u{0} 乙", "丙"])
    }

    /// Every Chinese literal in the code has an English entry, so a new string is not forgotten.
    func testChineseLiteralsInTheCodeHaveEnglish() throws {
        let table = try english()
        // Keys with every argument turned into the same mark as an interpolation.
        let keys = Set(table.keys.map {
            $0.replacingOccurrences(of: "%(?:\\d+\\$)?(?:@|lld|g|f)", with: "\u{0}", options: .regularExpression).replacingOccurrences(of: "%%", with: "%")
        })
        // Not UI text: lyric processing, file names to recognise, the language's own name, and Chinese-only number units.
        let skippedFiles: Set = ["ChineseConverter.swift", "LyricService.swift", "LyricSplitter.swift"]
        let skipped: Set = ["截圖 ", "截屏", "螢幕截圖", "螢幕快照", "繁體中文", "%.1f 億", "\u{0} 萬"]
        let sources = root.appendingPathComponent("Sources/GrindIsland")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var checked = 0
        for case let file as URL in files where file.pathExtension == "swift" && !skippedFiles.contains(file.lastPathComponent) {
            for line in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n") {
                for s in literals(line) where hasChinese(s) && !skipped.contains(s) {
                    checked += 1
                    XCTAssertTrue(keys.contains(s), "\(file.lastPathComponent): \(s)")
                }
            }
        }
        XCTAssertGreaterThan(checked, 300)
    }

    /// "A、B" typed straight into code would stay Chinese: a separator has to go through the table as well.
    func testSeparatorsAreTranslated() throws {
        let sources = root.appendingPathComponent("Sources/GrindIsland")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("separator: \"、\""), file.lastPathComponent)
        }
    }

    func testSavedLanguageIsReadByPrefix() {
        XCTAssertEqual(AppLanguage.of(nil), .system)
        XCTAssertEqual(AppLanguage.of(["zh-Hant-TW", "en"]), .chinese)
        XCTAssertEqual(AppLanguage.of(["en-GB"]), .english)
        XCTAssertEqual(AppLanguage.of(["ja"]), .system)
    }

    func testEnglishTokenCounts() {
        XCTAssertEqual(AIUsage.tokens(8_200, chinese: false), "8.2K")
        XCTAssertEqual(AIUsage.tokens(56_520_000, chinese: false), "56.5M")
    }
}
