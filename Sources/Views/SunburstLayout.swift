import CoreGraphics
import Foundation

/// One segment of the ring chart. Angles are fractions of a full turn: 0 at 12 o'clock, growing clockwise.
struct SunArc {
    enum Kind { case folder, file, smaller, measuring }

    /// Stays the same for the same item across layouts, so a change can be animated.
    struct Key: Hashable {
        let id: ObjectIdentifier
        let smaller: Bool
    }

    let key: Key
    /// The file or folder; nil for a "smaller items" arc.
    let node: FileNode?
    /// The folder this arc sits in.
    let owner: FileNode
    let kind: Kind
    /// 0 is the first ring around the center.
    let depth: Int
    var start: Double
    var end: Double
    let size: Int64
    /// How many items a "smaller items" arc stands for; 1 otherwise.
    let count: Int
    /// Color when the base folder is in the center.
    let tone: Tone
    /// Color when the detail folder is in the center (the same as `tone` outside it).
    let detailTone: Tone
}

/// A color before it meets light or dark mode: a hue and how many rings out it sits.
struct Tone: Equatable {
    var hue: Double
    var level: Int
    var neutral: Bool

    static func neutral(_ level: Int) -> Tone { Tone(hue: 0, level: level, neutral: true) }

    /// Red, green and blue from 0 to 1. Each ring out gets lighter and softer.
    func rgb(dark: Bool) -> (red: Double, green: Double, blue: Double) {
        let l = Double(min(max(level, 0), 6))
        if neutral {
            let gray = dark ? 0.36 + 0.03 * l : 0.80 + 0.025 * l
            return (gray, gray, gray)
        }
        let saturation = dark ? 0.62 * pow(0.80, l) : 0.58 * pow(0.76, l)
        let brightness = dark ? min(0.74 + 0.04 * l, 0.92) : min(0.84 + 0.035 * l, 0.98)
        return Tone.hsb(hue, saturation, brightness)
    }

    static func hsb(_ h: Double, _ s: Double, _ v: Double) -> (red: Double, green: Double, blue: Double) {
        let h6 = (h - floor(h)) * 6
        let i = Int(h6) % 6
        let f = h6 - floor(h6)
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch i {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }
}

enum SunburstLayout {
    /// Rings drawn around the center.
    static let rings = 5
    /// Arcs thinner than half a degree are merged into one "smaller items" arc per folder.
    static let minFraction = 0.5 / 360
    /// Files thinner than this share of the view are drawn gray.
    static let quietFile = 0.01

    /// `nodes` biggest first, keeping the order of equals. A finished folder is already sorted;
    /// the scanned folder's top level is not until its scan ends.
    static func biggestFirst(_ nodes: [FileNode]) -> [FileNode] {
        guard zip(nodes, nodes.dropFirst()).contains(where: { $0.size < $1.size }) else { return nodes }
        return nodes.enumerated()
            .sorted { $0.element.size != $1.element.size ? $0.element.size > $1.element.size : $0.offset < $1.offset }
            .map(\.element)
    }

    /// The hue of the `index`th folder around the center, spread by the golden angle so neighbors differ.
    static func hue(_ index: Int) -> Double {
        (0.6 + Double(index) * 0.381966).truncatingRemainder(dividingBy: 1)
    }

    /// Arcs for `base` in the center, `rings` deep.
    ///
    /// With `detail` (a folder somewhere below `base`), the arcs inside `detail` are laid out as finely
    /// and as deep as they would be with `detail` in the center, and carry `detailTone`. That one list
    /// animates a zoom between the two in both directions.
    static func arcs(base: FileNode, detail: FileNode? = nil,
                     isMeasuring: (FileNode) -> Bool = { _ in false }) -> [SunArc] {
        var path = Set<ObjectIdentifier>()
        var detailDepth = Int.min
        if let detail, detail !== base {
            var chain: [FileNode] = []
            var node: FileNode? = detail
            while let n = node, n !== base { chain.append(n); node = n.parent }
            if node === base {
                path = Set(chain.map(ObjectIdentifier.init))
                detailDepth = chain.count - 1
            }
        }
        let zoomTarget = detailDepth == Int.min ? nil : detail
        var result: [SunArc] = []

        /// Lays out the children of `folder` on ring `depth`, between `start` and `start + span`.
        /// `scale` is the span that counts as a full turn for the folder in the center.
        func visit(_ folder: FileNode, depth: Int, start: Double, span: Double,
                   hue: Double?, detailHue: Double?, inDetail: Bool, scale: Double) {
            let deepest = inDetail ? detailDepth + rings : rings - 1
            let onlyPath = depth > deepest
            if onlyPath && path.isEmpty { return }
            var total: Int64 = 0
            for child in folder.children { total += child.size }
            guard total > 0, span > 0 else { return }

            let threshold = minFraction * scale
            let isDetail = folder === zoomTarget
            var position = start
            var drawn = 0
            var smallSize: Int64 = 0, smallCount = 0
            for child in biggestFirst(folder.children) {
                let fraction = span * Double(child.size) / Double(total)
                let onPath = path.contains(ObjectIdentifier(child))
                if onlyPath && !onPath { continue }
                guard fraction >= threshold || onPath else {
                    smallSize += child.size
                    smallCount += 1
                    continue
                }
                let ownHue = depth == 0 ? SunburstLayout.hue(drawn) : (hue ?? 0)
                let childDetailHue: Double? = isDetail ? SunburstLayout.hue(drawn) : detailHue
                let quiet = !child.isDirectory && fraction < quietFile
                let quietInDetail = !child.isDirectory && fraction / scale < quietFile
                let tone = Tone(hue: ownHue, level: depth, neutral: quiet)
                let detailTone = inDetail
                    ? Tone(hue: childDetailHue ?? ownHue, level: depth - detailDepth - 1, neutral: quietInDetail)
                    : tone
                let measuring = child.isDirectory && isMeasuring(child)
                result.append(SunArc(
                    key: .init(id: ObjectIdentifier(child), smaller: false), node: child, owner: folder,
                    kind: measuring ? .measuring : (child.isDirectory ? .folder : .file),
                    depth: depth, start: position, end: position + fraction, size: child.size, count: 1,
                    tone: tone, detailTone: detailTone))
                if child.isDirectory {
                    let entersDetail = child === zoomTarget
                    visit(child, depth: depth + 1, start: position, span: fraction,
                          hue: ownHue, detailHue: childDetailHue,
                          inDetail: inDetail || entersDetail, scale: entersDetail ? fraction : scale)
                }
                position += fraction
                drawn += 1
            }
            let smallFraction = span * Double(smallSize) / Double(total)
            if smallCount > 0, smallFraction >= threshold {
                let level = inDetail ? depth - detailDepth - 1 : depth
                result.append(SunArc(
                    key: .init(id: ObjectIdentifier(folder), smaller: true), node: nil, owner: folder,
                    kind: .smaller, depth: depth, start: position, end: position + smallFraction,
                    size: smallSize, count: smallCount,
                    tone: .neutral(depth), detailTone: .neutral(level)))
            }
        }

        visit(base, depth: 0, start: 0, span: 1, hue: nil, detailHue: nil,
              inDetail: false, scale: 1)
        return result
    }

    /// How deep `node` sits below `base` (a child is 1), or nil when it is not below it.
    static func generations(from base: FileNode, to node: FileNode) -> Int? {
        var count = 0
        var current: FileNode? = node
        while let n = current {
            if n === base { return count }
            count += 1
            current = n.parent
        }
        return nil
    }

    /// The arc on ring `ring` that covers `fraction`, if any.
    static func arc(ring: Int, fraction: Double, in arcs: [SunArc]) -> SunArc? {
        arcs.first { $0.depth == ring && $0.start <= fraction && fraction < $0.end }
    }
}

/// Which part of the turn and which rings are on screen. A zoom animates between two of these.
struct ChartWindow: Equatable {
    var start = 0.0
    var end = 1.0
    /// Rings pushed into the center.
    var shift = 0.0

    /// `x` (a fraction of the base's turn) as a fraction of the visible turn, kept within 0...1.
    func map(_ x: Double) -> Double {
        let width = end - start
        guard width > 0 else { return 0 }
        return min(max((x - start) / width, 0), 1)
    }

    static func lerp(_ a: ChartWindow, _ b: ChartWindow, _ t: Double) -> ChartWindow {
        ChartWindow(start: a.start + (b.start - a.start) * t,
                    end: a.end + (b.end - a.end) * t,
                    shift: a.shift + (b.shift - a.shift) * t)
    }
}

/// Where the rings sit in a view of a given size, and what lies under a point.
struct RingGeometry {
    enum Spot: Equatable {
        case center
        case ring(Int, Double)
    }

    let center: CGPoint
    let radius: CGFloat
    let hole: CGFloat
    let ringWidth: CGFloat

    init(size: CGSize, inset: CGFloat = 12) {
        center = CGPoint(x: size.width / 2, y: size.height / 2)
        radius = max(0, min(size.width, size.height) / 2 - inset)
        hole = radius * 0.3
        ringWidth = (radius - hole) / CGFloat(SunburstLayout.rings)
    }

    /// Inner and outer radius of ring `ring` (fractional while animating), clipped to the chart. Nil when hidden.
    func radii(ring: Double) -> (inner: CGFloat, outer: CGFloat)? {
        let inner = hole + CGFloat(ring) * ringWidth
        let outer = inner + ringWidth
        let clippedInner = max(inner, hole), clippedOuter = min(outer, radius)
        guard clippedOuter - clippedInner > 0.5 else { return nil }
        return (clippedInner, clippedOuter)
    }

    /// The angle, in radians, of `fraction` of a turn (0 at 12 o'clock, clockwise on screen).
    static func angle(_ fraction: Double) -> Double { (fraction - 0.25) * 2 * .pi }

    func spot(at point: CGPoint) -> Spot? {
        let dx = Double(point.x - center.x), dy = Double(point.y - center.y)
        let distance = (dx * dx + dy * dy).squareRoot()
        if distance < Double(hole) { return .center }
        guard distance < Double(radius), ringWidth > 0 else { return nil }
        var fraction = atan2(dy, dx) / (2 * .pi) + 0.25
        if fraction < 0 { fraction += 1 }
        if fraction >= 1 { fraction -= 1 }
        return .ring(Int((distance - Double(hole)) / Double(ringWidth)), fraction)
    }
}

/// Eases a 0...1 progress in and out.
func easeInOut(_ t: Double) -> Double {
    let t = min(max(t, 0), 1)
    return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
}
