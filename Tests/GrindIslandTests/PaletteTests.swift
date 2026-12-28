import AppKit
import SwiftUI
import XCTest
@testable import GrindIsland

final class PaletteTests: XCTestCase {
    private func luminance(_ c: NSColor) -> Double {
        let s = c.usingColorSpace(.sRGB)!
        func lin(_ v: CGFloat) -> Double { v <= 0.03928 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(s.redComponent) + 0.7152 * lin(s.greenComponent) + 0.0722 * lin(s.blueComponent)
    }
    private func contrast(_ a: NSColor, _ b: NSColor) -> Double {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// The colours are used for text on the island (black, and tiles of 8% white) and in the settings window, light and dark.
    func testEveryColourIsReadableAsTextInBothLooks() throws {
        let colours: [(String, Color)] = [("blue", .flatBlue), ("green", .flatGreen), ("amber", .flatAmber),
                                          ("violet", .flatViolet), ("yellow", .flatYellow), ("rose", .flatRose)]
        let backgrounds: [NSAppearance.Name: [NSColor]] = [.darkAqua: [.black, NSColor(white: 0.16, alpha: 1), NSColor(white: 0.24, alpha: 1)],
                                                           .aqua: [.white, NSColor(white: 0.88, alpha: 1)]]
        for (look, grounds) in backgrounds {
            try XCTUnwrap(NSAppearance(named: look)).performAsCurrentDrawingAppearance {
                for (name, c) in colours {
                    let text = NSColor(c).usingColorSpace(.sRGB)!
                    if look == .darkAqua { XCTAssertGreaterThan(text.saturationComponent, 0.39, "\(name) looks grey on the island") }
                    for g in grounds { XCTAssertGreaterThanOrEqual(contrast(text, g), 4.5, "\(name) on \(g), \(look.rawValue)") }
                }
            }
        }
        XCTAssertGreaterThanOrEqual(contrast(NSColor(.flatRed), .white), 4.5)
        // "Clear" and "Reset" in the settings: rose on a button on a card, on the greyer window of older systems.
        try XCTUnwrap(NSAppearance(named: .aqua)).performAsCurrentDrawingAppearance {
            XCTAssertGreaterThanOrEqual(contrast(NSColor(.flatRose), NSColor(srgbRed: 0.79, green: 0.79, blue: 0.79, alpha: 1)), 4.5)
        }
    }
}
