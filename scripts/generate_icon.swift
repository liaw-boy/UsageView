import AppKit
import CoreGraphics
import Foundation

// Renders the UsageView AppIcon: three flat usage rings (Claude, Codex, Antigravity)
// on a light rounded square. All measures are on a 1024 grid.

let iconsetPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
let fm = FileManager.default
try? fm.removeItem(atPath: iconsetPath)
try fm.createDirectory(atPath: iconsetPath, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> Data? {
    let s = CGFloat(pixelSize)
    guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: pixelSize, height: pixelSize, bitsPerComponent: 8, bytesPerRow: 0,
                              space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    ctx.scaleBy(x: s / 1024, y: s / 1024)

    func color(_ hex: Int) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    ctx.setFillColor(color(0xD9E2DF))
    ctx.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                       cornerWidth: 186, cornerHeight: 186, transform: nil))
    ctx.fillPath()

    let center = CGPoint(x: 512, y: 512)
    let rings: [(radius: CGFloat, progress: CGFloat, track: Int, fill: Int)] = [
        (300, 0.80, 0xEBC6B6, 0xD9734E), // Claude
        (212, 0.62, 0xB4D2C7, 0x2F8F72), // Codex
        (124, 0.86, 0xB9CBE4, 0x4573B8), // Antigravity
    ]
    ctx.setLineWidth(66)
    ctx.setLineCap(.round)
    for ring in rings {
        ctx.setStrokeColor(color(ring.track))
        ctx.addArc(center: center, radius: ring.radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        // Starts at the top and goes clockwise.
        ctx.setStrokeColor(color(ring.fill))
        ctx.addArc(center: center, radius: ring.radius, startAngle: .pi / 2,
                   endAngle: .pi / 2 - .pi * 2 * ring.progress, clockwise: true)
        ctx.strokePath()
    }

    return ctx.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, px) in specs {
    if let data = renderIcon(pixelSize: px) {
        let url = URL(fileURLWithPath: iconsetPath).appendingPathComponent(name)
        try data.write(to: url)
    }
}
