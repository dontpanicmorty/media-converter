// Renders the app icon with AppKit.
// Usage: swift make_icon.swift <out.iconset | preview.png>
// The conversion arrows are centred and cut out of the sound bars, with a translucent white fill.
import AppKit

let target = CommandLine.arguments[1]
let arrowSize: CGFloat = 0.35   // conversion circle, as a fraction of the icon size
let arrowShade: CGFloat = 0.50  // opacity of the white arrow fill

func bitmap(_ px: Int, _ draw: (CGFloat) -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(CGFloat(px))
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSImage? {
    let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: weight).applying(.init(paletteColors: [color]))
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
}

func drawCentered(_ img: NSImage, in s: CGFloat, op: NSCompositingOperation = .sourceOver, alpha: CGFloat = 1) {
    let sz = img.size
    img.draw(in: NSRect(x: (s - sz.width) / 2, y: (s - sz.height) / 2, width: sz.width, height: sz.height),
             from: .zero, operation: op, fraction: alpha)
}

func render(_ px: Int) -> Data {
    // Sound bars on their own layer, so the arrows can cut into or fade them without touching the tile.
    let bars = bitmap(px) { s in
        if let wave = symbol("waveform", size: s * 0.54, weight: .semibold, color: .white) { drawCentered(wave, in: s) }
        if let gap = symbol("arrow.triangle.2.circlepath", size: s * arrowSize, weight: .bold, color: .black) {
            do {
                // Cut-out: punch the arrows plus a thin margin around them (cheap dilation by offset copies),
                // so a gradient-coloured gap separates the arrows from the bars.
                let d = s * 0.014
                for (dx, dy) in [(0.0, 0.0), (1, 0), (-1, 0), (0, 1), (0, -1), (0.7, 0.7), (-0.7, 0.7), (0.7, -0.7), (-0.7, -0.7)] {
                    let sz = gap.size
                    gap.draw(in: NSRect(x: (s - sz.width) / 2 + d * dx, y: (s - sz.height) / 2 + d * dy, width: sz.width, height: sz.height),
                             from: .zero, operation: .destinationOut, fraction: 1)
                }
            }
        }
    }
    let rep = bitmap(px) { s in
        let inset = s * 0.1
        let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
        NSGradient(colors: [NSColor(srgbRed: 0.98, green: 0.36, blue: 0.33, alpha: 1),
                            NSColor(srgbRed: 0.55, green: 0.24, blue: 0.93, alpha: 1)])!.draw(in: path, angle: -60)
        path.addClip()
        // Translucent white arrows over the background, so the circle reads as one shape across bars and gaps.
        if let shade = symbol("arrow.triangle.2.circlepath", size: s * arrowSize, weight: .bold, color: .white) {
            drawCentered(shade, in: s, alpha: arrowShade)
        }
        NSImage(cgImage: bars.cgImage!, size: NSSize(width: s, height: s)).draw(in: NSRect(x: 0, y: 0, width: s, height: s))
    }
    return rep.representation(using: .png, properties: [:])!
}

if target.hasSuffix(".png") {
    try! render(512).write(to: URL(fileURLWithPath: target))
} else {
    let out = URL(fileURLWithPath: target, isDirectory: true)
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                       ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
        try! render(px).write(to: out.appendingPathComponent("icon_\(name).png"))
    }
}
