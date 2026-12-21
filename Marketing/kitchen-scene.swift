import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Accelerate

// Composites the board, in a wood frame, onto the wall of a real kitchen photograph.
//
// Everything here is photographic: a licensed kitchen, a licensed wood texture, and a real
// screenshot of the running app. Nothing is painted to look like something it is not. The
// board is placed as a plain rectangle because the wall in this photograph is
// fronto-parallel -- the picture frame already hanging there has left and right edges of
// equal height, so a keystone would be a distortion invented rather than observed.

func load(_ path: String) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)
    else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}

func write(_ image: CGImage, to path: String) {
    guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                     UTType.png.identifier as CFString, 1, nil)
    else { exit(1) }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { exit(1) }
}

/// `opaque` drops the alpha channel. The App Store rejects screenshots that carry one,
/// and these are fully covered by the photograph anyway.
func newContext(_ w: Int, _ h: Int, opaque: Bool = false) -> CGContext {
    let info = opaque ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.premultipliedLast
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: info.rawValue)
    else { exit(1) }
    ctx.interpolationQuality = .high
    return ctx
}

// MARK: Framed board

/// Wraps the screenshot in a mitred wood frame.
///
/// The four rails are cut from the same texture and shaded differently -- top lightest,
/// bottom darkest -- because that is what a frame lit from above the room actually does,
/// and a frame of four identical strips reads immediately as a sticker.
func frameBoard(_ board: CGImage, wood: CGImage, railFraction: Double) -> CGImage {
    let bw = Double(board.width), bh = Double(board.height)
    let rail = bw * railFraction
    let w = Int(bw + rail * 2), h = Int(bh + rail * 2)
    let ctx = newContext(w, h)

    // Wood ground. Tiled small: one photograph stretched over the whole frame gives a
    // grain far coarser than a 40mm moulding really has, and coarse grain is what makes a
    // composited frame look like a sticker.
    let woodAspect = Double(wood.width) / Double(wood.height)
    let tileH = rail * 7.5
    ctx.saveGState()
    ctx.draw(wood, in: CGRect(x: 0, y: 0, width: tileH * woodAspect, height: tileH),
             byTiling: true)
    // Pull the colour back towards oak; the raw texture is more orange than this kitchen.
    ctx.setBlendMode(.saturation)
    ctx.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 0.38))
    ctx.fill(CGRect(x: 0, y: 0, width: Double(w), height: Double(h)))
    ctx.setBlendMode(.normal)
    ctx.setFillColor(CGColor(red: 0.35, green: 0.26, blue: 0.17, alpha: 0.16))
    ctx.fill(CGRect(x: 0, y: 0, width: Double(w), height: Double(h)))
    ctx.restoreGState()

    // Mitred rails, shaded. Corners meet on the diagonals.
    let outer = CGRect(x: 0, y: 0, width: Double(w), height: Double(h))
    let inner = CGRect(x: rail, y: rail, width: bw, height: bh)
    func rails() -> [(CGPath, Double)] {
        func path(_ pts: [CGPoint]) -> CGPath {
            let p = CGMutablePath(); p.addLines(between: pts); p.closeSubpath(); return p
        }
        let o = [CGPoint(x: outer.minX, y: outer.minY), CGPoint(x: outer.maxX, y: outer.minY),
                 CGPoint(x: outer.maxX, y: outer.maxY), CGPoint(x: outer.minX, y: outer.maxY)]
        let i = [CGPoint(x: inner.minX, y: inner.minY), CGPoint(x: inner.maxX, y: inner.minY),
                 CGPoint(x: inner.maxX, y: inner.maxY), CGPoint(x: inner.minX, y: inner.maxY)]
        return [
            (path([o[3], o[2], i[2], i[3]]),  0.10),   // top rail, catches the room light
            (path([o[0], o[1], i[1], i[0]]), -0.16),   // bottom rail, in its own shadow
            (path([o[0], i[0], i[3], o[3]]), -0.04),   // left
            (path([o[1], i[1], i[2], o[2]]), -0.09),   // right
        ]
    }
    for (path, delta) in rails() {
        ctx.saveGState()
        ctx.addPath(path); ctx.clip()
        if delta >= 0 {
            ctx.setFillColor(CGColor(red: 1, green: 0.98, blue: 0.94, alpha: delta))
        } else {
            ctx.setFillColor(CGColor(red: 0.07, green: 0.05, blue: 0.03, alpha: -delta))
        }
        ctx.fill(outer)
        ctx.restoreGState()
    }

    // The screen sits a little proud of nothing: a dark reveal where the frame meets glass.
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 0.05, green: 0.04, blue: 0.04, alpha: 0.85))
    ctx.setLineWidth(rail * 0.14)
    ctx.stroke(inner.insetBy(dx: -rail * 0.07, dy: -rail * 0.07))
    ctx.restoreGState()

    ctx.draw(board, in: inner)

    // A faint diagonal sheen across the glass. Low alpha: a wall display in a bright room
    // picks up some of it, but a strong reflection would hide the thing being advertised.
    ctx.saveGState()
    ctx.clip(to: inner)
    let space = CGColorSpaceCreateDeviceRGB()
    if let sheen = CGGradient(colorsSpace: space,
                              colors: [CGColor(red: 1, green: 1, blue: 1, alpha: 0.055),
                                       CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
                                       CGColor(red: 1, green: 1, blue: 1, alpha: 0.025)] as CFArray,
                              locations: [0, 0.55, 1]) {
        ctx.drawLinearGradient(sheen,
                               start: CGPoint(x: inner.minX, y: inner.maxY),
                               end: CGPoint(x: inner.maxX, y: inner.minY),
                               options: [])
    }
    ctx.restoreGState()

    guard let out = ctx.makeImage() else { exit(1) }
    return out
}

// MARK: Scene

let a = CommandLine.arguments
guard a.count >= 12 else {
    FileHandle.standardError.write("usage: kitchenscene board.png kitchen.jpg wood.jpg out.png dx dy dw dh cx cy cw ch\n".data(using: .utf8)!)
    exit(2)
}
let boardPath = a[1], kitchenPath = a[2], woodPath = a[3], outPath = a[4]
let dx = Double(a[5])!, dy = Double(a[6])!, dw = Double(a[7])!, dh = Double(a[8])!
let cx = Double(a[9])!, cy = Double(a[10])!, cw = Double(a[11])!, ch = Double(a[12])!

guard let board = load(boardPath), let kitchen = load(kitchenPath), let wood = load(woodPath)
else { FileHandle.standardError.write("cannot load inputs\n".data(using: .utf8)!); exit(1) }

let framed = frameBoard(board, wood: wood, railFraction: 0.034)

let KW = kitchen.width, KH = kitchen.height
let ctx = newContext(KW, KH)
ctx.draw(kitchen, in: CGRect(x: 0, y: 0, width: KW, height: KH))

// Destination given in image coordinates with y measured DOWN from the top, which is how
// the crops used to find it were measured. CoreGraphics counts up, hence the flip.
let rect = CGRect(x: dx, y: Double(KH) - dy - dh, width: dw, height: dh)

// Light spill on the wall behind the board, before the board itself.
ctx.saveGState()
if let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                         colors: [CGColor(red: 0.85, green: 0.90, blue: 1.0, alpha: 0.13),
                                  CGColor(red: 0.85, green: 0.90, blue: 1.0, alpha: 0.0)] as CFArray,
                         locations: [0, 1]) {
    ctx.drawRadialGradient(glow,
                           startCenter: CGPoint(x: rect.midX, y: rect.midY), startRadius: rect.height * 0.35,
                           endCenter: CGPoint(x: rect.midX, y: rect.midY), endRadius: rect.height * 1.05,
                           options: [])
}
ctx.restoreGState()

// Contact shadow: a wall-mounted panel sits a couple of inches off the plaster.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: rect.width * 0.035, height: -rect.height * 0.018),
              blur: rect.width * 0.09,
              color: CGColor(red: 0.08, green: 0.06, blue: 0.05, alpha: 0.55))
ctx.draw(framed, in: rect)
ctx.restoreGState()

guard let composed = ctx.makeImage() else { exit(1) }

// MARK: Crop and focus

// CGImage.cropping(to:) measures from the TOP-left, unlike the drawing context above,
// which measures from the bottom. Mixing the two silently slides the crop down the wall.
let crop = CGRect(x: cx, y: cy, width: cw, height: ch)
guard let cropped = composed.cropping(to: crop) else { exit(1) }

let outW = 2880, outH = 1800
let final = newContext(outW, outH, opaque: true)
final.draw(cropped, in: CGRect(x: 0, y: 0, width: outW, height: outH))

// Hold the eye on the board: darken the corners slightly. Subtle enough to read as lighting
// rather than as a filter.
final.saveGState()
// Board centre, in the final image. crop is top-down, the context is bottom-up.
let boardMidYTopDown = dy + dh / 2
let bx = (rect.midX - crop.minX) / crop.width * Double(outW)
let by = (1 - (boardMidYTopDown - cy) / ch) * Double(outH)
if let vignette = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                             colors: [CGColor(red: 0, green: 0, blue: 0, alpha: 0.0),
                                      CGColor(red: 0, green: 0, blue: 0, alpha: 0.0),
                                      CGColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 0.30)] as CFArray,
                             locations: [0, 0.42, 1]) {
    final.drawRadialGradient(vignette,
                             startCenter: CGPoint(x: bx, y: by), startRadius: 0,
                             endCenter: CGPoint(x: bx, y: by), endRadius: Double(outW) * 0.78,
                             options: [.drawsAfterEndLocation])
}
final.restoreGState()

guard let image = final.makeImage() else { exit(1) }
write(image, to: outPath)
print("  \(outPath)  \(outW)x\(outH)   board \(Int(dw))x\(Int(dh)) at (\(Int(dx)),\(Int(dy)))")
