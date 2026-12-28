import AppKit
import SwiftUI

/// The app's colours: flat but vivid (the user does not want them greyed). Each has a lighter shade for dark backgrounds (the island is always one)
/// and a darker one for the settings window in light mode, so that text in it keeps a contrast of 4.5:1 (PaletteTests).
extension Color {
    static let flatBlue = flat("blue", dark: (0.35, 0.80, 1.00), light: (0.16, 0.37, 0.58))
    static let flatGreen = flat("green", dark: (0.40, 0.87, 0.50), light: (0.14, 0.42, 0.24))
    static let flatAmber = flat("amber", dark: (1.00, 0.72, 0.32), light: (0.55, 0.33, 0.02))
    static let flatViolet = flat("violet", dark: (0.75, 0.60, 1.00), light: (0.40, 0.32, 0.62))
    static let flatYellow = flat("yellow", dark: (1.00, 0.84, 0.04), light: (0.46, 0.36, 0.02))
    static let flatRose = flat("rose", dark: (1.00, 0.50, 0.62), light: (0.68, 0.20, 0.22))
    /// Behind white text: a tile that is recording.
    static let flatRed = Color(red: 0.76, green: 0.24, blue: 0.22)

    private static func flat(_ name: String, dark: (CGFloat, CGFloat, CGFloat), light: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: name) { look in
            let c = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
}
