// Draws the app icon (original artwork) and writes Support/AppIcon.icns.
// Usage: swift scripts/make-icon.swift   (from the project folder; needs iconutil, part of macOS)
import AppKit
import SwiftUI

/// A black cat on a plain marigold tile: flat colours, no glow, gradient or shadow.
struct Icon: View {
    /// The 16–64 px artwork: drawn for its size (bigger tile, cat and eyes, on whole pixels), not the large icon shrunk,
    /// so it stays crisp in Finder lists and the settings sidebar.
    var small = false

    var body: some View {
        ZStack {
            // macOS icon grid: an 824pt rounded square centred on the 1024 canvas. Small sizes: 896, so its edges land on
            // whole pixels at 16 and 32 px (1 and 2 px margins).
            RoundedRectangle(cornerRadius: small ? 202 : 186, style: .continuous)
                .fill(Color(red: 0xE9 / 255.0, green: 0xA9 / 255.0, blue: 0x3A / 255.0))
                .frame(width: small ? 896 : 824, height: small ? 896 : 824)
            CatHead().fill(Color(white: 0x16 / 255.0)).scaleEffect(small ? 1.25 : 1).offset(y: small ? 16 : 0)
            ForEach([-1.0, 1.0], id: \.self) { side in
                Capsule().fill(Color(red: 1, green: 0xF6 / 255.0, blue: 0xE0 / 255.0))
                    .frame(width: small ? 128 : 70, height: small ? 192 : 124)   // small: 2 × 3 px at 16 px
                    .offset(x: side * (small ? 128 : 109), y: small ? 32 : 28)
            }
        }
        .frame(width: 1024, height: 1024)
    }
}

/// The island as a cat's head, on the 1024 canvas.
struct CatHead: Shape {
    func path(in _: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        var c = Path()
        c.move(to: p(262, 470))
        c.addLine(to: p(300, 300)); c.addQuadCurve(to: p(340, 290), control: p(312, 268))
        c.addLine(to: p(432, 372)); c.addLine(to: p(592, 372))
        c.addLine(to: p(684, 290)); c.addQuadCurve(to: p(724, 300), control: p(712, 268))
        c.addLine(to: p(762, 470)); c.addQuadCurve(to: p(800, 570), control: p(800, 520))
        c.addQuadCurve(to: p(640, 720), control: p(800, 720))
        c.addLine(to: p(384, 720)); c.addQuadCurve(to: p(224, 570), control: p(224, 720))
        c.addQuadCurve(to: p(262, 470), control: p(224, 520))
        c.closeSubpath()
        return c
    }
}

@MainActor func run() throws {
    let fm = FileManager.default
    let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
    try? fm.removeItem(at: set)
    try fm.createDirectory(at: set, withIntermediateDirectories: true)
    for (size, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
        let px = size * scale
        let r = ImageRenderer(content: Icon(small: px <= 64).scaleEffect(CGFloat(px) / 1024).frame(width: CGFloat(px), height: CGFloat(px)))
        r.scale = 1
        guard let cg = r.cgImage, let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { continue }
        let name = scale == 1 ? "icon_\(size)x\(size).png" : "icon_\(size)x\(size)@2x.png"
        try png.write(to: set.appendingPathComponent(name))
    }
    let out = URL(fileURLWithPath: "Support/AppIcon.icns")
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    p.arguments = ["-c", "icns", set.path, "-o", out.path]
    try p.run(); p.waitUntilExit()
    // A preview next to it, for looking at the design.
    let r = ImageRenderer(content: Icon()); r.scale = 1
    if let cg = r.cgImage, let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
        try png.write(to: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon-preview.png"))
    }
    print(p.terminationStatus == 0 ? "wrote \(out.path)" : "iconutil failed")
}
try MainActor.assumeIsolated { try run() }
