// Generates DayBoard's app icon.
//
// The icon is code, not a drawing: every dimension is a fraction of the canvas, so it can
// be re-rendered at any size or tweaked (color, proportions) without a design tool and
// without resampling artefacts. The PNGs in Assets.xcassets are outputs of this file — edit
// here, then re-run:
//
//     swift Tools/GenerateAppIcon.swift Sources/App/Assets.xcassets/AppIcon.appiconset
//
// Needs a full Xcode toolchain (DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer).

import AppKit
import CoreGraphics

let outDir = CommandLine.arguments[1]

func hex(_ v: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((v >> 16) & 0xFF) / 255,
            green: CGFloat((v >> 8) & 0xFF) / 255,
            blue: CGFloat(v & 0xFF) / 255, alpha: a)
}

/// Renders the DayBoard mark at any size.
///
/// Drawn natively per size rather than downscaled from one master: every dimension is a
/// fraction of the canvas, so a 32pt icon gets crisp edges instead of a resampled blur.
///
/// `flat` fills the whole canvas with no rounding, padding or shadow — the App Store's
/// marketing icon must be opaque and square, while the macOS icons carry their own
/// squircle and shadow.
func render(size: CGFloat, flat: Bool) -> CGImage {
    let cs = CGColorSpaceCreateDeviceRGB()
    let c = CGContext(data: nil, width: Int(size), height: Int(size),
                      bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

    let inset: CGFloat = flat ? 0 : size * 0.0977   // 100/1024
    let box = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let side = box.width
    let corner = flat ? 0 : side * 0.2246

    func squircle(_ r: CGRect, _ rad: CGFloat) -> CGPath {
        CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil)
    }
    func rounded(_ r: CGRect, _ rad: CGFloat, _ color: CGColor) {
        c.addPath(squircle(r, rad)); c.setFillColor(color); c.fillPath()
    }

    if !flat {
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -size * 0.0176),
                    blur: size * 0.041, color: hex(0x000000, 0.30))
        c.addPath(squircle(box, corner))
        c.setFillColor(hex(0x0C1226))
        c.fillPath()
        c.restoreGState()
    }

    c.saveGState()
    c.addPath(squircle(box, corner))
    c.clip()

    let bg = CGGradient(colorsSpace: cs,
                        colors: [hex(0x1B2A4A), hex(0x0C1226)] as CFArray,
                        locations: [0, 1])!
    c.drawLinearGradient(bg, start: CGPoint(x: 0, y: box.maxY),
                         end: CGPoint(x: 0, y: box.minY), options: [])
    let sheen = CGGradient(colorsSpace: cs,
                           colors: [hex(0xFFFFFF, 0.20), hex(0xFFFFFF, 0)] as CFArray,
                           locations: [0, 1])!
    c.drawLinearGradient(sheen, start: CGPoint(x: 0, y: box.maxY),
                         end: CGPoint(x: 0, y: box.maxY - side * 0.45), options: [])

    let cx = box.midX
    let horizon = box.midY - side * 0.02
    let radius = side * 0.28

    c.saveGState()
    c.addArc(center: CGPoint(x: cx, y: horizon), radius: radius,
             startAngle: 0, endAngle: .pi, clockwise: false)
    c.closePath(); c.clip()
    let sun = CGGradient(colorsSpace: cs,
                         colors: [hex(0xFFC65C), hex(0xFF7A3D)] as CFArray,
                         locations: [0, 1])!
    c.drawLinearGradient(sun, start: CGPoint(x: 0, y: horizon + radius),
                         end: CGPoint(x: 0, y: horizon), options: [])
    c.restoreGState()

    // Horizon rule: the sun rests on it, and it reads as the calendar's header.
    let ruleH = max(1, side * 0.026)
    let ruleW = side * 0.70
    rounded(CGRect(x: cx - ruleW / 2, y: horizon - ruleH, width: ruleW, height: ruleH),
            ruleH / 2, hex(0xFFFFFF, 0.9))

    let cell = side * 0.095, gap = side * 0.032
    let cols = 4, rows = 3
    let gw = cell * CGFloat(cols) + gap * CGFloat(cols - 1)
    let ox = cx - gw / 2
    let top = horizon - ruleH - side * 0.055 - cell
    for row in 0..<rows {
        for col in 0..<cols {
            let r = CGRect(x: ox + CGFloat(col) * (cell + gap),
                           y: top - CGFloat(row) * (cell + gap),
                           width: cell, height: cell)
            let today = (row == 0 && col == 2)
            rounded(r, cell * 0.3, today ? hex(0xFFB020) : hex(0xFFFFFF, 0.30))
        }
    }
    c.restoreGState()
    return c.makeImage()!
}

func write(_ image: CGImage, _ name: String) {
    let url = URL(fileURLWithPath: "\(outDir)/\(name)")
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

// macOS idiom: 16/32/128/256/512 at 1x and 2x.
for base in [16, 32, 128, 256, 512] {
    write(render(size: CGFloat(base), flat: false), "mac-\(base).png")
    write(render(size: CGFloat(base * 2), flat: false), "mac-\(base)@2x.png")
}
// App Store marketing icon: opaque, square, no rounding.
write(render(size: 1024, flat: true), "marketing-1024.png")
print("rendered \(5 * 2 + 1) images")
