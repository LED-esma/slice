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

    /// Red, green and blue from 0 to 1. Each ring out gets lighter and softer, but never so light
    /// that it fades into the window: in light mode the brightest a ring may get is capped, so even
    /// the outer ring and the gray arcs stay about 1.7:1 against white.
    func rgb(dark: Bool) -> (red: Double, green: Double, blue: Double) {
        let l = Double(min(max(level, 0), 6))
        if neutral {
            let gray = dark ? 0.38 + 0.035 * l : 0.68 + 0.02 * l
            return (gray, gray, gray)
        }
        let saturation = dark ? 0.62 * pow(0.82, l) : 0.60 * pow(0.84, l)
        let brightness = dark ? min(0.74 + 0.04 * l, 0.92) : min(0.84 + 0.03 * l, 0.97)
        let color = Tone.hsb(hue, saturation, brightness)
        guard !dark else { return color }
        return Tone.capLuminance(color, at: 0.34 + 0.06 * l)
    }

    /// `color` darkened, keeping its hue, until its relative luminance is at most `cap`.
    static func capLuminance(_ color: (red: Double, green: Double, blue: Double), at cap: Double)
        -> (red: Double, green: Double, blue: Double) {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        func encoded(_ c: Double) -> Double { c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }
        let (r, g, b) = (linear(color.red), linear(color.green), linear(color.blue))
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        guard luminance > cap else { return color }
        let k = cap / luminance
        return (encoded(r * k), encoded(g * k), encoded(b * k))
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

    /// The list's order: folders not scanned yet first, by name, then the rest biggest first.
    static func listOrder(_ nodes: [FileNode]) -> [FileNode] {
        let closed = nodes.filter { $0.status == .notScanned }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return closed + biggestFirst(nodes.filter { $0.status != .notScanned })
    }

    /// Arcs for `base` in the center, `rings` deep.
    ///
    /// With `detail` (a folder somewhere below `base`), the arcs inside `detail` are laid out as finely
    /// and as deep as they would be with `detail` in the center, and carry `detailTone`. That one list
    /// animates a zoom between the two in both directions.
    ///
    /// `colors` remembers each item's color; with `remember` false (while a scan runs) new items get
    /// a color for now, and the sizes at the end of the scan decide the colors that are kept.
    static func arcs(base: FileNode, detail: FileNode? = nil,
                     isMeasuring: (FileNode) -> Bool = { _ in false },
                     colors: ColorBook = ColorBook(), remember: Bool = true) -> [SunArc] {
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
                   swatch: Swatch?, detailSwatch: Swatch?, inDetail: Bool, scale: Double) {
            let deepest = inDetail ? detailDepth + rings : rings - 1
            let onlyPath = depth > deepest
            if onlyPath && path.isEmpty { return }
            var total: Int64 = 0
            for child in folder.children { total += child.size }
            guard total > 0, span > 0 else { return }

            let threshold = minFraction * scale
            let isDetail = folder === zoomTarget
            // Only the folder in the center and the one being zoomed to hand out colors; deeper rings inherit.
            var dealer = depth == 0 || isDetail ? colors.dealer(for: folder.path, remember: remember) : nil
            var position = start
            var smallSize: Int64 = 0, smallCount = 0
            for child in biggestFirst(folder.children) {
                let fraction = span * Double(child.size) / Double(total)
                let onPath = path.contains(ObjectIdentifier(child))
                if onlyPath && !onPath { continue }
                // Its size is unknown, so it has no slice and does not count as a smaller item either.
                if child.status == .notScanned { continue }
                guard fraction >= threshold || onPath else {
                    smallSize += child.size
                    smallCount += 1
                    continue
                }
                let quiet = !child.isDirectory && fraction < quietFile
                let quietInDetail = !child.isDirectory && fraction / scale < quietFile
                // A gray item takes no color, so the colors go to the items big enough to show one.
                var dealt: Swatch?
                if dealer != nil { dealt = (isDetail ? quietInDetail : quiet) ? .plain : dealer?.swatch(for: child.name) }
                let own = depth == 0 ? (dealt ?? .plain) : (swatch ?? .plain)
                let childDetail: Swatch? = isDetail ? dealt : detailSwatch
                let tone = Tone(hue: own.hue, level: own.level(ring: depth), neutral: quiet)
                let inner = childDetail ?? own
                let detailTone = inDetail
                    ? Tone(hue: inner.hue, level: inner.level(ring: depth - detailDepth - 1), neutral: quietInDetail)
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
                          swatch: own, detailSwatch: childDetail,
                          inDetail: inDetail || entersDetail, scale: entersDetail ? fraction : scale)
                }
                position += fraction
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

        visit(base, depth: 0, start: 0, span: 1, swatch: nil, detailSwatch: nil,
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

    /// What the menus act on: `selected`, while it sits somewhere inside `focus` (so the chart can show it).
    static func target(selected: FileNode?, focus: FileNode?) -> FileNode? {
        guard let selected, let focus, selected !== focus, generations(from: focus, to: selected) != nil else {
            return nil
        }
        return selected
    }

    /// The arc that shows `node`: its own, else the "smaller items" arc it was merged into,
    /// else the nearest folder above it that is drawn. A folder the scan left closed is never merged.
    static func markedArc(for node: FileNode, in arcs: [SunArc]) -> SunArc? {
        if let own = arcs.first(where: { $0.node === node }) { return own }
        if node.status != .notScanned, let parent = node.parent,
           let merged = arcs.first(where: { $0.node == nil && $0.owner === parent }) {
            return merged
        }
        var up = node.parent
        while let folder = up {
            if let arc = arcs.first(where: { $0.node === folder }) { return arc }
            up = folder.parent
        }
        return nil
    }
}

/// What a folder's dealer hands one child: a hue, and whether it is the pale take on that hue.
struct Swatch: Equatable {
    var hue: Double
    var pale: Bool

    static let plain = Swatch(hue: 0, pale: false)

    /// The tone level on `ring` (0 is the first ring). A pale family starts two rings lighter and
    /// climbs half as fast, so it never gets lighter than the outer ring of a full one.
    func level(ring: Int) -> Int {
        pale ? min(2 + (max(ring, 0) + 1) / 2, SunburstLayout.rings - 1) : ring
    }
}

/// Which color each item has had, by path, for the whole session. An item keeps its color when
/// siblings are trashed, put back or change order, and when the same folder is scanned again.
final class ColorBook {
    /// Hues far apart on the wheel, in the order they are handed out (biggest item first): blue, red,
    /// green, orange, purple, teal, pink, gold. The closest pair, orange and gold, is 0.08 of a turn apart.
    /// A folder with more than eight colored items goes round again in pale, so sixteen differ.
    static let hues: [Double] = [0.60, 0.985, 0.36, 0.075, 0.76, 0.49, 0.88, 0.155]
    /// The smallest hue distance between any two colors, as a fraction of a turn.
    static let minimumDistance = 0.08

    /// Slot per item name, per folder path. Slots 0 to 7 are `hues`; 8 to 15 are the same hues, pale.
    private var slots: [String: [String: Int]] = [:]
    /// Per folder path, the hue it showed when it was opened: its biggest item takes that one.
    private var leads: [String: Int] = [:]
    private var sessionRoot: String?

    /// Forgets every color when the scanned folder is a different one than last time.
    func startSession(root: String) {
        guard root != sessionRoot else { return }
        sessionRoot = root
        slots = [:]
        leads = [:]
    }

    /// `folder` is about to go in the center and shows `hue` now. Its biggest item keeps that hue,
    /// so the chart does not change color under the pointer. The first time counts.
    func open(_ folder: String, showing hue: Double) {
        guard leads[folder] == nil, let slot = ColorBook.hues.firstIndex(of: hue) else { return }
        leads[folder] = slot
    }

    func dealer(for folder: String, remember: Bool) -> Dealer {
        Dealer(book: self, folder: folder, remember: remember, known: slots[folder] ?? [:],
               lead: leads[folder] ?? 0)
    }

    /// Hands out colors to the children of one folder, biggest first.
    struct Dealer {
        let book: ColorBook
        let folder: String
        let remember: Bool
        /// Every name that has a color in this folder: remembered ones (even if trashed) and this pass's.
        var known: [String: Int]
        /// The hand-out order: every hue starting from the folder's own, then the same round again, pale.
        private let order: [Int]
        private var previous: Int?

        init(book: ColorBook, folder: String, remember: Bool, known: [String: Int], lead: Int) {
            (self.book, self.folder, self.remember, self.known) = (book, folder, remember, known)
            let count = ColorBook.hues.count
            let round = (0..<count).map { (lead + $0) % count }
            order = round + round.map { $0 + count }
        }

        mutating func swatch(for name: String) -> Swatch {
            let slot = known[name] ?? newSlot()
            if known[name] == nil {
                known[name] = slot
                if remember { book.slots[folder, default: [:]][name] = slot }
            }
            previous = slot
            let count = ColorBook.hues.count
            return Swatch(hue: ColorBook.hues[slot % count], pale: slot >= count)
        }

        /// The least used color, never the hue of the arc just before. While a color is free, the
        /// first free one in hand-out order. Once all are taken, the one given last (to a smaller item),
        /// so the biggest items keep a color of their own.
        private func newSlot() -> Int {
            let count = ColorBook.hues.count
            var uses = [Int](repeating: 0, count: count * 2)
            for slot in known.values { uses[slot] += 1 }
            let open = order.filter { previous == nil || $0 % count != previous! % count }
            guard let fewest = open.map({ uses[$0] }).min() else { return 0 }
            let candidates = open.filter { uses[$0] == fewest }
            return (fewest == 0 ? candidates.first : candidates.last) ?? 0
        }
    }
}

/// A change of tree under the same center: arcs slide from their old places to their new ones.
struct ArcMorph {
    let old: [SunArc.Key: (Double, Double)]
    /// New arcs that open up from an angle.
    let grow: [SunArc.Key: Double]
    /// New arcs that fade in where they are.
    let fadeIn: Set<SunArc.Key>
    /// Arcs that left, with the angle they shrink toward.
    let ghosts: [(SunArc, Double)]

    /// Nil when nothing moves.
    init?(from old: [SunArc], to new: [SunArc]) {
        var oldPlaces: [SunArc.Key: (Double, Double)] = [:]
        var owners = Set<ObjectIdentifier>()
        for arc in old {
            oldPlaces[arc.key] = (arc.start, arc.end)
            owners.insert(ObjectIdentifier(arc.owner))
        }
        let newKeys = Set(new.map(\.key))
        var grow: [SunArc.Key: Double] = [:]
        var growAnchor: [ObjectIdentifier: Double] = [:]
        var fadeIn = Set<SunArc.Key>()
        // Arcs come parent first, so a new folder's anchor is known before its children's.
        for arc in new where oldPlaces[arc.key] == nil {
            if let anchor = growAnchor[ObjectIdentifier(arc.owner)] {
                grow[arc.key] = anchor
                if let node = arc.node { growAnchor[ObjectIdentifier(node)] = anchor }
            } else if owners.contains(ObjectIdentifier(arc.owner)) {
                // Put back among siblings: it opens up from its start.
                grow[arc.key] = arc.start
                if let node = arc.node { growAnchor[ObjectIdentifier(node)] = arc.start }
            } else {
                // A folder's contents arriving for the first time: they fade in.
                fadeIn.insert(arc.key)
            }
        }
        var ghosts: [(SunArc, Double)] = []
        var ghostAnchor: [ObjectIdentifier: Double] = [:]
        for arc in old where !newKeys.contains(arc.key) {
            let anchor = ghostAnchor[ObjectIdentifier(arc.owner)] ?? arc.start
            if let node = arc.node { ghostAnchor[ObjectIdentifier(node)] = anchor }
            ghosts.append((arc, anchor))
        }
        if grow.isEmpty && fadeIn.isEmpty && ghosts.isEmpty && !new.contains(where: { arc in
            oldPlaces[arc.key].map { $0.0 != arc.start || $0.1 != arc.end } ?? false
        }) { return nil }
        (self.old, self.grow, self.fadeIn, self.ghosts) = (oldPlaces, grow, fadeIn, ghosts)
    }

    /// Where an arc of the new layout is drawn at `progress` (0 to 1), and how opaque.
    func place(_ arc: SunArc, at progress: Double) -> (start: Double, end: Double, alpha: Double) {
        if let (s, e) = old[arc.key] {
            return (s + (arc.start - s) * progress, e + (arc.end - e) * progress, 1)
        }
        if let anchor = grow[arc.key] {
            return (anchor + (arc.start - anchor) * progress, anchor + (arc.end - anchor) * progress, 1)
        }
        return (arc.start, arc.end, fadeIn.contains(arc.key) ? progress : 1)
    }

    /// The arc of the new layout drawn on ring `ring` at `fraction` at `progress`.
    /// Arcs on their way out, and arcs still mostly faded out, are not hit.
    func arc(ring: Int, fraction: Double, in arcs: [SunArc], at progress: Double) -> SunArc? {
        arcs.first { arc in
            guard arc.depth == ring else { return false }
            let place = place(arc, at: progress)
            return place.alpha >= 0.5 && place.start <= fraction && fraction < place.end
        }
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
