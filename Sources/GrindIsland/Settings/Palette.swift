import AppKit
import SwiftUI

/// The app's colours: flat and a little muted. Each has a lighter shade for dark backgrounds (the island is always one)
/// and a darker one for the settings window in light mode, so that text in it keeps a contrast of 4.5:1 (PaletteTests).
extension Color {
    static let flatBlue = flat("blue", dark: (0.55, 0.72, 0.90), light: (0.16, 0.37, 0.58))
    static let flatGreen = flat("green", dark: (0.50, 0.76, 0.56), light: (0.14, 0.42, 0.24))
    static let flatAmber = flat("amber", dark: (0.93, 0.70, 0.38), light: (0.55, 0.33, 0.02))
    static let flatViolet = flat("violet", dark: (0.72, 0.66, 0.88), light: (0.40, 0.32, 0.62))
    static let flatYellow = flat("yellow", dark: (0.90, 0.78, 0.45), light: (0.46, 0.36, 0.02))
    static let flatRose = flat("rose", dark: (0.92, 0.58, 0.58), light: (0.68, 0.20, 0.22))
    /// Behind white text: a tile that is recording.
    static let flatRed = Color(red: 0.76, green: 0.24, blue: 0.22)

    private static func flat(_ name: String, dark: (CGFloat, CGFloat, CGFloat), light: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: name) { look in
            let c = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
}
