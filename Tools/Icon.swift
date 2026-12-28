// xcrun swift Tools/Icon.swift /tmp/Knock.iconset
// iconutil -c icns /tmp/Knock.iconset -o Resources/Knock.icns
import AppKit

guard CommandLine.arguments.count == 2, CommandLine.arguments[1].hasSuffix(".iconset") else {
    throw NSError(domain: "Usage: swift Tools/Icon.swift <destination>.iconset", code: 64)
}
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

private func c(_ value: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255,
        blue: CGFloat(value & 255) / 255, alpha: alpha)
}
private func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

func render(_ size: Int) -> Data {
    let scale = CGFloat(size) / 1024
    let compact = size <= 32
    let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    let g = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    g.translateBy(x: 0, y: CGFloat(size))
    g.scaleBy(x: scale, y: -scale)
    g.setLineCap(.round)
    g.setLineJoin(.round)

    func inside(_ shape: CGPath, _ actions: () -> Void) {
        g.saveGState()
        g.addPath(shape)
        g.clip()
        actions()
        g.restoreGState()
    }
    func gradient(_ shape: CGPath, _ colors: [CGColor], _ start: CGPoint, _ end: CGPoint) {
        inside(shape) {
            let ramp = CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: nil)!
            g.drawLinearGradient(
                ramp, start: start, end: end,
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }
    func glow(_ at: CGPoint, _ radius: CGFloat, _ rgb: Int, _ opacity: CGFloat) {
        let colors = [c(rgb, opacity), c(rgb, 0)] as CFArray
        let ramp = CGGradient(colorsSpace: srgb, colors: colors, locations: nil)!
        g.drawRadialGradient(
            ramp, startCenter: at, startRadius: 0,
            endCenter: at, endRadius: radius, options: [])
    }
    func lit(_ offset: CGFloat, _ blur: CGFloat, _ shade: CGColor, _ actions: () -> Void) {
        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: -offset * scale), blur: blur * scale, color: shade)
        actions()
        g.restoreGState()
    }
    func fill(_ shape: CGPath, _ color: CGColor) {
        g.addPath(shape)
        g.setFillColor(color)
        g.fillPath()
    }
    func stroke(_ shape: CGPath, _ color: CGColor, _ width: CGFloat) {
        g.addPath(shape)
        g.setStrokeColor(color)
        g.setLineWidth(width)
        g.strokePath()
    }
    func disc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2), transform: nil)
    }
    func shifted(_ shape: CGPath, by y: CGFloat) -> CGPath {
        var shift = CGAffineTransform(translationX: 0, y: y)
        return shape.copy(using: &shift)!
    }

    let tile = CGMutablePath()
    tile.move(to: p(512, 100))
    for turn in 0...3 {
        let rotate = CGAffineTransform(translationX: 512, y: 512).rotated(by: CGFloat(turn) * .pi / 2)
        func corner(_ x: CGFloat, _ y: CGFloat) -> CGPoint { p(x, y).applying(rotate) }
        tile.addLine(to: corner(112, -412))
        tile.addCurve(to: corner(302, -389), control1: corner(218, -412), control2: corner(261, -408))
        tile.addCurve(to: corner(389, -302), control1: corner(340, -372), control2: corner(372, -340))
        tile.addCurve(to: corner(412, -112), control1: corner(408, -261), control2: corner(412, -218))
        tile.addLine(to: corner(412, 0))
    }
    tile.closeSubpath()
    lit(13, 20, c(0x020c23, 0.42)) { fill(tile, c(0x06122b)) }
    gradient(tile, [c(0x213c67), c(0x102541), c(0x040c21)], p(410, 105), p(630, 886))
    inside(tile) {
        glow(p(305, 110), 526, 0x5394dc, 0.54)
        glow(p(855, 525), 460, 0x00577c, 0.36)
        glow(p(350, 920), 490, 0x1d6289, 0.24)
        stroke(tile, c(0xc6efff, 0.20), 7)
    }

    // A foreshortened glass surface above a chamfered metal frame.
    let pad = CGMutablePath()
    pad.move(to: p(310, 267))
    pad.addLine(to: p(714, 267))
    pad.addCurve(to: p(793, 338), control1: p(765, 267), control2: p(785, 289))
    pad.addLine(to: p(849, 645))
    pad.addCurve(to: p(770, 740), control1: p(860, 708), control2: p(835, 740))
    pad.addLine(to: p(254, 740))
    pad.addCurve(to: p(175, 645), control1: p(189, 740), control2: p(164, 708))
    pad.addLine(to: p(231, 338))
    pad.addCurve(to: p(310, 267), control1: p(239, 289), control2: p(259, 267))
    pad.closeSubpath()
    let base = shifted(pad, by: 32)
    lit(38, 56, c(0x000511, 0.80)) { fill(base, c(0x022a45)) }
    lit(6, 10, c(0x000817, 0.63)) { fill(base, c(0x062e4b)) }
    gradient(
        base, [0x459bb3, 0x94eef3, 0x3b9caf, 0x38768d, 0x63afbc, 0x2e7388, 0x0a3959].map { c($0) },
        p(173, 690), p(850, 690))
    gradient(pad, [c(0xd3fff6), c(0x8ff2ec), c(0x42c1d3), c(0x2d93c4)], p(389, 262), p(630, 776))
    inside(pad) {
        glow(p(294, 340), 360, 0xf4ffff, 0.56)
        glow(p(763, 418), 312, 0x7dffde, 0.80)
        stroke(pad, c(0x127f96, 0.35), 26)
        stroke(pad, c(0xd6fff9, 0.94), 16)
    }
    stroke(pad, c(0xe4ffff, 0.7), 3)

    // The two channels follow the perspective lines of the touch surface.
    for side: CGFloat in [-1, 1] {
        func position(_ y: CGFloat) -> CGPoint { p(512 + side * (211 + (y - 299) * 0.158), y) }
        func rail(_ start: CGFloat, _ end: CGFloat, _ width: CGFloat) -> CGPath {
            let line = CGMutablePath()
            line.move(to: position(start))
            line.addLine(to: position(end))
            return line.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
        }
        let track = rail(382, 644, compact ? 71 : 58)
        fill(shifted(track, by: 4), c(0xe0ffff, 0.84))
        gradient(track, [c(0x0b3557), c(0x176480), c(0x0e6582)], position(355), position(648))
        let y: CGFloat = side < 0 ? 395 : 515
        let thumb = rail(y, y + 116, compact ? 43 : 34)
        lit(0, 21, c(0x40fff4)) { fill(thumb, c(0x95fffb)) }
        gradient(thumb, [c(0xffffff), c(0xadffeb)], position(y), position(y + 116))
    }

    // A single tap, silhouetted in the glass.
    let hand = CGMutablePath()
    hand.move(to: p(435, 547))
    hand.addLine(to: p(435, 416))
    hand.addCurve(to: p(488, 416), control1: p(435, 379), control2: p(488, 379))
    hand.addLine(to: p(488, 495))
    hand.addCurve(to: p(541, 503), control1: p(494, 465), control2: p(539, 468))
    hand.addCurve(to: p(593, 520), control1: p(554, 477), control2: p(594, 493))
    hand.addCurve(to: p(642, 550), control1: p(615, 505), control2: p(642, 523))
    hand.addLine(to: p(642, 580))
    hand.addCurve(to: p(566, 668), control1: p(642, 636), control2: p(611, 668))
    hand.addLine(to: p(512, 668))
    hand.addCurve(to: p(440, 636), control1: p(480, 668), control2: p(463, 660))
    hand.addLine(to: p(374, 561))
    hand.addCurve(to: p(405, 525), control1: p(349, 531), control2: p(378, 504))
    hand.closeSubpath()
    fill(shifted(hand, by: 5), c(0xdcfff6, 0.74))
    gradient(hand, [c(0x183c5c), c(0x092340)], p(422, 401), p(512, 666))
    let arc = CGMutablePath()
    arc.addArc(
        center: p(461.5, 413), radius: 72, startAngle: -.pi * 0.94, endAngle: -.pi * 0.06, clockwise: false)
    stroke(arc, c(0x104669), compact ? 32 : 22)

    let r: CGFloat = compact ? 85 : 67
    inside(tile) { glow(p(730, 244), 159, 0xff9829, 0.56) }
    lit(11, 19, c(0x573013, 0.43)) { fill(disc(730, 244, r), c(0xfb8410)) }
    gradient(disc(730, 244, r), [c(0xffec93), c(0xffaf2a), c(0xff6112)], p(707, 182), p(736, 311))
    stroke(disc(730, 244, r), c(0xfff4d7, 0.88), compact ? 13 : 7)
    if !compact { fill(disc(730, 244, 25), c(0xffffef)) }

    let bitmap = NSBitmapImageRep(cgImage: g.makeImage()!)
    return bitmap.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    for multiplier in 1...2 {
        let name = "icon_\(points)x\(points)" + (multiplier == 2 ? "@2x" : "") + ".png"
        try render(points * multiplier).write(to: directory.appendingPathComponent(name), options: .atomic)
    }
}
