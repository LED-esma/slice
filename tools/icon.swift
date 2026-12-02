// Draws the app icon: swift tools/icon.swift Resources/Assets.xcassets/AppIcon.appiconset
import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments[1])

func hsb(_ h: Double, _ s: Double, _ b: Double) -> CGColor {
    NSColor(calibratedHue: h, saturation: s, brightness: b, alpha: 1).cgColor
}

// Slices as (hue, share of the parent, children). Same hues as the app's sunburst.
struct Slice { var hue: Double; var share: Double; var kids: [Slice] = [] }
let chart: [Slice] = [
    Slice(hue: 0.60, share: 0.34, kids: [Slice(hue: 0.60, share: 0.6, kids: [Slice(hue: 0.60, share: 0.5)]), Slice(hue: 0.60, share: 0.4)]),
    Slice(hue: 0.985, share: 0.22, kids: [Slice(hue: 0.985, share: 0.7, kids: [Slice(hue: 0.985, share: 0.6)]), Slice(hue: 0.985, share: 0.3)]),
    Slice(hue: 0.36, share: 0.18, kids: [Slice(hue: 0.36, share: 1, kids: [Slice(hue: 0.36, share: 0.55)])]),
    Slice(hue: 0.075, share: 0.15, kids: [Slice(hue: 0.075, share: 0.65), Slice(hue: 0.075, share: 0.35)]),
    Slice(hue: 0.76, share: 0.11, kids: [Slice(hue: 0.76, share: 1)]),
]

func render(_ size: Int) -> Data {
    let s = CGFloat(size), k = s / 1024
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // macOS icon grid: the plate is 824 of 1024, with a soft shadow below it.
    let plate = CGRect(x: 100 * k, y: 100 * k, width: 824 * k, height: 824 * k)
    let path = CGPath(roundedRect: plate, cornerWidth: 185 * k, cornerHeight: 185 * k, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 24 * k, color: CGColor(gray: 0, alpha: 0.28))
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.addPath(path); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [
        CGColor(red: 1, green: 1, blue: 1, alpha: 1), CGColor(red: 0.89, green: 0.90, blue: 0.93, alpha: 1)] as CFArray,
        locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: plate.maxY), end: CGPoint(x: 0, y: plate.minY), options: [])
    ctx.restoreGState()

    // Three rings around a clear center.
    let center = CGPoint(x: s / 2, y: s / 2)
    let rings: [(CGFloat, CGFloat)] = [(120, 198), (206, 276), (284, 348)]
    func draw(_ slices: [Slice], ring: Int, from: Double, span: Double) {
        guard ring < rings.count else { return }
        let (r0, r1) = (rings[ring].0 * k, rings[ring].1 * k)
        let total = slices.reduce(0) { $0 + $1.share }
        var a = from
        for sl in slices {
            let w = span * sl.share / total
            // Angles run clockwise from the top; Core Graphics runs counterclockwise from the right.
            let gap = Double(5 * k) / Double(r1) / 2
            let start = CGFloat(.pi / 2 - (a + w) * 2 * .pi + gap), end = CGFloat(.pi / 2 - a * 2 * .pi - gap)
            if end > start {
                let p = CGMutablePath()
                p.addArc(center: center, radius: r1, startAngle: start, endAngle: end, clockwise: false)
                p.addArc(center: center, radius: r0, startAngle: end, endAngle: start, clockwise: true)
                p.closeSubpath()
                let l = Double(ring)
                ctx.setFillColor(hsb(sl.hue, 0.82 - 0.17 * l, 0.92 - 0.0 * l))
                ctx.addPath(p); ctx.fillPath()
            }
            draw(sl.kids, ring: ring + 1, from: a, span: w * (sl.kids.isEmpty ? 0 : min(1, sl.kids.reduce(0) { $0 + $1.share })))
            a += w
        }
    }
    draw(chart, ring: 0, from: 0, span: 1)

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 64, 128, 256, 512, 1024] {
    try! render(size).write(to: outDir.appendingPathComponent("icon_\(size).png"))
}
