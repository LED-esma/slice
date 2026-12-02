import SwiftUI

/// The ring chart. Drawn in one Canvas (no view per slice) so a huge tree stays smooth.
struct SunburstView: View {
    @Environment(ScanModel.self) private var model
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The arcs last drawn at rest, and what they were drawn for, so a change can animate from them.
    @State private var previous: [SunArc] = []
    @State private var previousKey: ChartKey?
    @State private var previousBase: FileNode?
    @State private var transition: Transition?
    @State private var overCenter = false

    private struct ChartKey: Equatable {
        let focus: ObjectIdentifier?
        let revision: Int
        let scanning: Bool
    }

    private var key: ChartKey {
        ChartKey(focus: browser.focus.map(ObjectIdentifier.init), revision: model.revision,
                 scanning: model.state == .scanning)
    }

    var body: some View {
        let arcs = browser.arcs()
        let pulsing = !reduceMotion && arcs.contains { $0.kind == .measuring }
        GeometryReader { proxy in
            let geometry = RingGeometry(size: proxy.size)
            TimelineView(.animation(minimumInterval: nil, paused: transition == nil && !pulsing)) { timeline in
                Canvas { context, _ in
                    draw(in: &context, geometry: geometry, arcs: arcs, now: timeline.date)
                }
            }
            .overlay {
                CenterLabel(overCenter: overCenter && browser.canGoUp)
                    .frame(width: geometry.hole * 1.7, height: geometry.hole * 1.7)
                    .position(geometry.center)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hover(at: point, geometry: geometry, arcs: arcs)
                case .ended: hover(at: nil, geometry: geometry, arcs: arcs)
                }
            }
            .onTapGesture { point in click(at: point, geometry: geometry, arcs: arcs) }
            .contextMenu { contextMenu }
        }
        .onChange(of: key, initial: true) { old, new in update(from: old, to: new, arcs: arcs) }
        .accessibilityElement()
        .accessibilityLabel("Ring chart of \(browser.focus?.name ?? "")")
        .accessibilityValue(browser.focus.map { formatBytes($0.size) } ?? "")
    }

    @ViewBuilder private var contextMenu: some View {
        if case .node(let node) = browser.hovered {
            ItemActions(node: node)
        }
    }

    // MARK: Pointer

    private func item(at point: CGPoint?, geometry: RingGeometry, arcs: [SunArc]) -> (center: Bool, arc: SunArc?) {
        guard transition == nil || transition?.isZoom == false, let point, let spot = geometry.spot(at: point) else {
            return (false, nil)
        }
        switch spot {
        case .center: return (true, nil)
        case .ring(let ring, let fraction): return (false, SunburstLayout.arc(ring: ring, fraction: fraction, in: arcs))
        }
    }

    private func hover(at point: CGPoint?, geometry: RingGeometry, arcs: [SunArc]) {
        let (center, arc) = item(at: point, geometry: geometry, arcs: arcs)
        if overCenter != center { overCenter = center }
        let new: Browser.Hover? = arc.map { arc in
            arc.node.map(Browser.Hover.node) ?? .smaller(owner: arc.owner, size: arc.size, count: arc.count)
        }
        if browser.hovered != new { browser.hovered = new }
    }

    private func click(at point: CGPoint, geometry: RingGeometry, arcs: [SunArc]) {
        let (center, arc) = item(at: point, geometry: geometry, arcs: arcs)
        if center { browser.goUp(); return }
        guard let arc else { return }
        if let node = arc.node {
            if browser.canZoom(into: node) { browser.zoom(into: node) } else { browser.selected = node }
        } else if arc.owner !== browser.focus {
            browser.zoom(into: arc.owner)
        }
    }

    // MARK: Animation

    private enum Transition {
        /// Moving the center between a folder and one below it. `arcs` is laid out for the upper one.
        case zoom(arcs: [SunArc], from: ChartWindow, to: ChartWindow, towardDetail: Bool, start: Date)
        /// The tree changed under the same center: arcs slide from their old places to their new ones.
        case morph(old: [SunArc.Key: (Double, Double)], grow: [SunArc.Key: Double], fadeIn: Set<SunArc.Key>,
                   ghosts: [(SunArc, Double)], start: Date, duration: Double)

        var isZoom: Bool { if case .zoom = self { true } else { false } }
        var start: Date {
            switch self {
            case .zoom(_, _, _, _, let start), .morph(_, _, _, _, let start, _): start
            }
        }
        var duration: Double {
            switch self {
            case .zoom: 0.32
            case .morph(_, _, _, _, _, let duration): duration
            }
        }
    }

    private func update(from old: ChartKey, to new: ChartKey, arcs: [SunArc]) {
        defer {
            previous = arcs
            previousKey = new
            previousBase = browser.focus
        }
        guard !reduceMotion, previousKey != nil else { transition = nil; return }
        let now = Date()
        if old.focus != new.focus {
            transition = zoomTransition(arcs: arcs, now: now)
        } else if old.revision != new.revision || old.scanning != new.scanning {
            // Live scan updates glide quickly; a trash or undo takes the full beat.
            transition = morph(from: previous, to: arcs, now: now, duration: model.state == .scanning ? 0.18 : 0.3)
        }
        guard let transition else { return }
        let started = transition.start
        Task {
            try? await Task.sleep(for: .seconds(transition.duration))
            if self.transition?.start == started { self.transition = nil }
        }
    }

    /// A zoom between the old center and the new one, when one holds the other.
    private func zoomTransition(arcs: [SunArc], now: Date) -> Transition? {
        guard let newFocus = browser.focus, let oldFocus = previousBase else { return nil }
        let down = SunburstLayout.generations(from: oldFocus, to: newFocus)
        let up = SunburstLayout.generations(from: newFocus, to: oldFocus)
        let upper: FileNode, lower: FileNode, steps: Int
        if let down { (upper, lower, steps) = (oldFocus, newFocus, down) }
        else if let up { (upper, lower, steps) = (newFocus, oldFocus, up) }
        else { return nil }
        guard steps > 0 else { return nil }
        let combined = SunburstLayout.arcs(base: upper, detail: lower, isMeasuring: browser.isMeasuring)
        guard let lowerArc = combined.first(where: { $0.node === lower }) else { return nil }
        let inner = ChartWindow(start: lowerArc.start, end: lowerArc.end, shift: Double(steps))
        let outer = ChartWindow()
        return .zoom(arcs: combined, from: down != nil ? outer : inner, to: down != nil ? inner : outer,
                     towardDetail: down != nil, start: now)
    }

    private func morph(from old: [SunArc], to new: [SunArc], now: Date, duration: Double) -> Transition? {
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
        return .morph(old: oldPlaces, grow: grow, fadeIn: fadeIn, ghosts: ghosts, start: now, duration: duration)
    }

    // MARK: Drawing

    private func draw(in context: inout GraphicsContext, geometry: RingGeometry, arcs: [SunArc], now: Date) {
        let dark = colorScheme == .dark
        let center = geometry.center

        // A quiet track under the rings, so unfilled rings and an empty folder still read as a ring chart.
        var plate = Path(ellipseIn: CGRect(x: center.x - geometry.radius, y: center.y - geometry.radius,
                                           width: geometry.radius * 2, height: geometry.radius * 2))
        plate.addEllipse(in: CGRect(x: center.x - geometry.hole, y: center.y - geometry.hole,
                                    width: geometry.hole * 2, height: geometry.hole * 2))
        context.fill(plate, with: .color(.primary.opacity(dark ? 0.05 : 0.035)), style: FillStyle(eoFill: true))

        let separator = Color(nsColor: .windowBackgroundColor)
        let pulse = 0.5 + 0.5 * sin(now.timeIntervalSinceReferenceDate * 2 * .pi / 1.6)
        let highlight = highlightTest()

        func paint(_ arc: SunArc, start: Double, end: Double, ring: Double, tone: Tone, alpha: Double) {
            guard end - start > 0.00005, let (inner, outer) = geometry.radii(ring: ring) else { return }
            var path = Path()
            let a0 = Angle(radians: RingGeometry.angle(start)), a1 = Angle(radians: RingGeometry.angle(end))
            path.addArc(center: center, radius: outer, startAngle: a0, endAngle: a1, clockwise: false)
            path.addArc(center: center, radius: inner, startAngle: a1, endAngle: a0, clockwise: true)
            path.closeSubpath()
            let (r, g, b) = tone.rgb(dark: dark)
            var opacity = alpha
            if arc.kind == .measuring { opacity *= reduceMotion ? 0.55 : 0.4 + 0.3 * pulse }
            if let highlight, !highlight(arc) { opacity *= 0.45 }
            context.fill(path, with: .color(Color(red: r, green: g, blue: b).opacity(opacity)))
            context.stroke(path, with: .color(separator), lineWidth: 1)
        }

        let progress = transition.map { easeInOut(now.timeIntervalSince($0.start) / $0.duration) } ?? 1
        switch transition {
        case .zoom(let zoomArcs, let from, let to, let towardDetail, _):
            let window = ChartWindow.lerp(from, to, progress)
            let mix = towardDetail ? progress : 1 - progress
            for arc in zoomArcs {
                let tone = mix <= 0 ? arc.tone : (mix >= 1 ? arc.detailTone : blend(arc.tone, arc.detailTone, mix))
                paint(arc, start: window.map(arc.start), end: window.map(arc.end),
                      ring: Double(arc.depth) - window.shift, tone: tone, alpha: 1)
            }
        case .morph(let old, let grow, let fadeIn, let ghosts, _, _):
            for (ghost, anchor) in ghosts {
                let keep = 1 - progress
                paint(ghost, start: anchor + (ghost.start - anchor) * keep, end: anchor + (ghost.end - anchor) * keep,
                      ring: Double(ghost.depth), tone: ghost.tone, alpha: keep)
            }
            for arc in arcs {
                var start = arc.start, end = arc.end, alpha = 1.0
                if let (s, e) = old[arc.key] {
                    start = s + (arc.start - s) * progress
                    end = e + (arc.end - e) * progress
                } else if let anchor = grow[arc.key] {
                    start = anchor + (arc.start - anchor) * progress
                    end = anchor + (arc.end - anchor) * progress
                } else if fadeIn.contains(arc.key) {
                    alpha = progress
                }
                paint(arc, start: start, end: end, ring: Double(arc.depth), tone: arc.tone, alpha: alpha)
            }
        case nil:
            // Until onChange has seen a new tree, keep drawing the old one so nothing flashes.
            let shown = previousKey == nil || previousKey == key ? arcs : previous
            for arc in shown {
                paint(arc, start: arc.start, end: arc.end, ring: Double(arc.depth), tone: arc.tone, alpha: 1)
            }
        }

        if overCenter && browser.canGoUp {
            let hole = Path(ellipseIn: CGRect(x: center.x - geometry.hole + 2, y: center.y - geometry.hole + 2,
                                              width: geometry.hole * 2 - 4, height: geometry.hole * 2 - 4))
            context.fill(hole, with: .color(.primary.opacity(0.06)))
        }
    }

    /// When something is under the pointer: which arcs stay bright (it and everything inside it).
    private func highlightTest() -> ((SunArc) -> Bool)? {
        switch browser.hovered {
        case nil: return nil
        case .smaller(let owner, _, _):
            return { $0.node == nil && $0.owner === owner }
        case .node(let target):
            return { arc in
                var node: FileNode? = arc.node ?? arc.owner
                if arc.node == nil && arc.owner === target { return true }
                while let n = node {
                    if n === target { return true }
                    node = n.parent
                }
                return false
            }
        }
    }

    private func blend(_ a: Tone, _ b: Tone, _ t: Double) -> Tone {
        // Hues travel the short way round the wheel.
        var delta = b.hue - a.hue
        if delta > 0.5 { delta -= 1 } else if delta < -0.5 { delta += 1 }
        let hue = (a.hue + delta * t + 1).truncatingRemainder(dividingBy: 1)
        let level = Int((Double(a.level) + Double(b.level - a.level) * t).rounded())
        return Tone(hue: hue, level: level, neutral: t < 0.5 ? a.neutral : b.neutral)
    }
}

/// The text in the middle of the rings: the folder in the center, or what is under the pointer.
private struct CenterLabel: View {
    @Environment(Browser.self) private var browser
    @Environment(ScanModel.self) private var model
    let overCenter: Bool

    var body: some View {
        let _ = model.revision
        VStack(spacing: 3) {
            if overCenter {
                Image(systemName: "arrow.up")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 2)
            }
            Text(title)
                .font(.headline)
                .lineLimit(2)
                .truncationMode(.middle)
            Text(formatBytes(size))
                .font(.system(.title2, design: .rounded).weight(.semibold))
                .monospacedDigit()
            if let detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .multilineTextAlignment(.center)
        .minimumScaleFactor(0.7)
    }

    private var focus: FileNode? { browser.focus }

    private var title: String {
        switch browser.hovered {
        case .node(let node): node.name
        case .smaller(_, _, let count): count == 1 ? "1 smaller item" : "\(count.formatted()) smaller items"
        case nil: focus?.name ?? ""
        }
    }

    private var size: Int64 {
        switch browser.hovered {
        case .node(let node): node.size
        case .smaller(_, let size, _): size
        case nil: focus?.size ?? 0
        }
    }

    private var detail: String? {
        guard let focus else { return nil }
        if browser.hovered == nil {
            let files = focus.fileCount
            return files == 1 ? "1 file" : "\(files.formatted()) files"
        }
        guard focus.size > 0 else { return nil }
        let share = Double(size) / Double(focus.size)
        return share.formatted(.percent.precision(.fractionLength(share < 0.1 ? 1 : 0)))
    }
}

/// Bytes in the same units Finder uses.
func formatBytes(_ count: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
}
