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
    @State private var pointerInChart = false
    @State private var pointer = Pointer()

    /// Where the pointer last was over the chart. A class, so moving the pointer does not redraw by itself.
    private final class Pointer {
        var point: CGPoint?
        var geometry: RingGeometry?
    }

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
        let target = browser.target
        let hovered = browser.hovered
        let pulsing = !reduceMotion && arcs.contains { $0.kind == .measuring }
        GeometryReader { proxy in
            let geometry = RingGeometry(size: proxy.size)
            TimelineView(.animation(minimumInterval: nil, paused: transition == nil && !pulsing)) { timeline in
                Canvas { context, _ in
                    draw(in: &context, geometry: geometry, arcs: arcs, target: target, hovered: hovered,
                         now: timeline.date)
                }
            }
            .background { KeyWindowWatcher { isKey, point in keyChanged(isKey, pointer: point, geometry: geometry) } }
            .overlay {
                // Under the pointer while it is on the chart; otherwise what the menus act on.
                CenterLabel(shown: (pointerInChart ? hovered : nil) ?? target.map(Browser.Hover.node),
                            overCenter: overCenter && browser.canGoUp)
                    .frame(width: geometry.hole * 1.7, height: geometry.hole * 1.7)
                    .position(geometry.center)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hover(at: point, geometry: geometry)
                case .ended: hover(at: nil, geometry: geometry)
                }
            }
            .onTapGesture { point in click(at: point, geometry: geometry) }
            .overlay { RightClickCatcher { point in menu(at: point, geometry: geometry) } }
        }
        .onChange(of: key, initial: true) { old, new in update(from: old, to: new, arcs: arcs) }
        .accessibilityElement()
        .accessibilityLabel("Ring chart of \(browser.focus?.name ?? "")")
        .accessibilityValue(browser.focus.map { formatBytes($0.size) } ?? "")
    }

    // MARK: Pointer

    /// The arcs drawn while nothing animates. Until onChange has seen a new tree, the old one stays up.
    private var restingArcs: [SunArc] {
        previousKey == nil || previousKey == key ? browser.arcs() : previous
    }

    private func progress(at now: Date) -> Double {
        transition.map { easeInOut(now.timeIntervalSince($0.start) / $0.duration) } ?? 1
    }

    /// What is drawn under `point` right now: the center, an arc, or nothing. Nothing is hit during a zoom.
    private func item(at point: CGPoint?, geometry: RingGeometry, now: Date = Date()) -> (center: Bool, arc: SunArc?) {
        guard let point, let spot = geometry.spot(at: point) else { return (false, nil) }
        switch (spot, transition) {
        case (_, .zoom): return (false, nil)
        case (.center, _): return (true, nil)
        case (.ring(let ring, let fraction), .morph(let morph, _, _)):
            return (false, morph.arc(ring: ring, fraction: fraction, in: browser.arcs(), at: progress(at: now)))
        case (.ring(let ring, let fraction), nil):
            return (false, SunburstLayout.arc(ring: ring, fraction: fraction, in: restingArcs))
        }
    }

    /// The window became key (hover picks up from where the pointer really is) or stopped being key.
    private func keyChanged(_ isKey: Bool, pointer point: CGPoint?, geometry: RingGeometry) {
        browser.windowIsKey = isKey
        if isKey, let point {
            hover(at: point, geometry: geometry)
        } else {
            // Leaves a list row's hover alone: that is the list's.
            pointer.point = nil
            if pointerInChart { pointerInChart = false }
            if overCenter { overCenter = false }
        }
    }

    private func hover(at point: CGPoint?, geometry: RingGeometry) {
        // A covered or background window keeps getting pointer moves; they do not count.
        let point = browser.windowIsKey ? point : nil
        pointer.point = point
        pointer.geometry = geometry
        if pointerInChart != (point != nil) { pointerInChart = point != nil }
        if point == nil {
            if overCenter { overCenter = false }
            if browser.hovered != nil { browser.hovered = nil }
        } else {
            refreshHover()
        }
    }

    /// Finds again what is under a still pointer, after the arcs moved under it.
    private func refreshHover() {
        guard pointerInChart, let geometry = pointer.geometry else { return }
        let (center, arc) = item(at: pointer.point, geometry: geometry)
        if overCenter != center { overCenter = center }
        let new: Browser.Hover? = arc.map { arc in
            arc.node.map(Browser.Hover.node) ?? .smaller(owner: arc.owner, size: arc.size, count: arc.count)
        }
        if browser.hovered != new { browser.hovered = new }
    }

    private func click(at point: CGPoint, geometry: RingGeometry) {
        let (center, arc) = item(at: point, geometry: geometry)
        if center { browser.goUp(); return }
        guard let arc else {
            if geometry.spot(at: point) == nil { browser.selected = nil }
            return
        }
        if let node = arc.node {
            if browser.canZoom(into: node) { browser.zoom(into: node) } else { browser.selected = node }
        } else if arc.owner !== browser.focus {
            browser.zoom(into: arc.owner)
        }
    }

    /// A right-click selects what is drawn under the pointer at that moment, and its menu acts on it.
    private func menu(at point: CGPoint, geometry: RingGeometry) -> NSMenu? {
        pointer.point = point
        pointer.geometry = geometry
        guard let node = item(at: point, geometry: geometry).arc?.node else { return nil }
        browser.selected = node
        browser.hovered = .node(node)
        let menu = NSMenu()
        menu.autoenablesItems = false
        if browser.canZoom(into: node) {
            menu.addItem(ActionItem("Zoom In") { [browser] in browser.zoom(into: node) })
        }
        menu.addItem(ActionItem("Show in Finder") { [browser] in browser.reveal(node) })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Move to Trash", enabled: browser.canTrash(node)) { [browser] in browser.trash(node) })
        return menu
    }

    // MARK: Animation

    private enum Transition {
        /// Moving the center between a folder and one below it. `arcs` is laid out for the upper one.
        case zoom(arcs: [SunArc], from: ChartWindow, to: ChartWindow, towardDetail: Bool, start: Date)
        /// The tree changed under the same center: arcs slide from their old places to their new ones.
        case morph(ArcMorph, start: Date, duration: Double)

        var start: Date {
            switch self {
            case .zoom(_, _, _, _, let start), .morph(_, let start, _): start
            }
        }
        var duration: Double {
            switch self {
            case .zoom: 0.32
            case .morph(_, _, let duration): duration
            }
        }
    }

    private func update(from old: ChartKey, to new: ChartKey, arcs: [SunArc]) {
        defer {
            previous = arcs
            previousKey = new
            previousBase = browser.focus
            refreshHover()
        }
        guard !reduceMotion, previousKey != nil else { transition = nil; return }
        let now = Date()
        if old.focus != new.focus {
            // A zoom you asked for animates; a new center that comes with new scan data (Scan Again finding
            // your folder again) is simply shown.
            transition = old.revision == new.revision ? zoomTransition(arcs: arcs, now: now) : nil
        } else if old.revision != new.revision || old.scanning != new.scanning {
            // Live scan updates glide quickly; a trash or undo takes the full beat.
            transition = ArcMorph(from: previous, to: arcs).map {
                .morph($0, start: now, duration: model.state == .scanning ? 0.18 : 0.3)
            }
        }
        guard let transition else { return }
        let started = transition.start
        Task {
            try? await Task.sleep(for: .seconds(transition.duration))
            if self.transition?.start == started {
                self.transition = nil
                refreshHover()
            }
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
        let combined = browser.zoomArcs(base: upper, detail: lower)
        guard let lowerArc = combined.first(where: { $0.node === lower }) else { return nil }
        let inner = ChartWindow(start: lowerArc.start, end: lowerArc.end, shift: Double(steps))
        let outer = ChartWindow()
        return .zoom(arcs: combined, from: down != nil ? outer : inner, to: down != nil ? inner : outer,
                     towardDetail: down != nil, start: now)
    }

    // MARK: Drawing

    private func draw(in context: inout GraphicsContext, geometry: RingGeometry, arcs: [SunArc],
                      target: FileNode?, hovered: Browser.Hover?, now: Date) {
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
        let highlight = highlightTest(hovered)
        var marked: SunArc.Key?
        var markedPath: Path?

        func paint(_ arc: SunArc, start: Double, end: Double, ring: Double, tone: Tone, alpha: Double) {
            guard end - start > 0.00005, let (inner, outer) = geometry.radii(ring: ring) else { return }
            var path = Path()
            if end - start > 0.99999 {
                // A whole ring: two circles, so no edge is drawn across it at 12 o'clock.
                path.addEllipse(in: CGRect(x: center.x - outer, y: center.y - outer, width: outer * 2, height: outer * 2))
                path.addEllipse(in: CGRect(x: center.x - inner, y: center.y - inner, width: inner * 2, height: inner * 2))
            } else {
                let a0 = Angle(radians: RingGeometry.angle(start)), a1 = Angle(radians: RingGeometry.angle(end))
                path.addArc(center: center, radius: outer, startAngle: a0, endAngle: a1, clockwise: false)
                path.addArc(center: center, radius: inner, startAngle: a1, endAngle: a0, clockwise: true)
                path.closeSubpath()
            }
            let (r, g, b) = tone.rgb(dark: dark)
            var opacity = alpha
            if arc.kind == .measuring { opacity *= reduceMotion ? 0.55 : 0.4 + 0.3 * pulse }
            if let highlight, !highlight(arc) { opacity *= 0.7 }
            context.fill(path, with: .color(Color(red: r, green: g, blue: b).opacity(opacity)), style: FillStyle(eoFill: true))
            context.stroke(path, with: .color(separator), lineWidth: 1)
            if arc.key == marked { markedPath = path }
        }

        let progress = progress(at: now)
        switch transition {
        case .zoom(let zoomArcs, let from, let to, let towardDetail, _):
            marked = target.flatMap { SunburstLayout.markedArc(for: $0, in: zoomArcs)?.key }
            let window = ChartWindow.lerp(from, to, progress)
            let mix = towardDetail ? progress : 1 - progress
            for arc in zoomArcs {
                let tone = mix <= 0 ? arc.tone : (mix >= 1 ? arc.detailTone : blend(arc.tone, arc.detailTone, mix))
                paint(arc, start: window.map(arc.start), end: window.map(arc.end),
                      ring: Double(arc.depth) - window.shift, tone: tone, alpha: 1)
            }
        case .morph(let morph, _, _):
            marked = target.flatMap { SunburstLayout.markedArc(for: $0, in: arcs)?.key }
            for (ghost, anchor) in morph.ghosts {
                let keep = 1 - progress
                paint(ghost, start: anchor + (ghost.start - anchor) * keep, end: anchor + (ghost.end - anchor) * keep,
                      ring: Double(ghost.depth), tone: ghost.tone, alpha: keep)
            }
            for arc in arcs {
                let place = morph.place(arc, at: progress)
                paint(arc, start: place.start, end: place.end, ring: Double(arc.depth), tone: arc.tone,
                      alpha: place.alpha)
            }
        case nil:
            let shown = restingArcs
            marked = target.flatMap { SunburstLayout.markedArc(for: $0, in: shown)?.key }
            for arc in shown {
                paint(arc, start: arc.start, end: arc.end, ring: Double(arc.depth), tone: arc.tone, alpha: 1)
            }
        }

        // What the menus act on: outlined in the text color, so it reads in either mode and not by color alone.
        if let markedPath {
            context.stroke(markedPath, with: .color(separator), style: StrokeStyle(lineWidth: 5, lineJoin: .round))
            context.stroke(markedPath, with: .color(.primary), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
        }

        if overCenter && browser.canGoUp {
            let hole = Path(ellipseIn: CGRect(x: center.x - geometry.hole + 2, y: center.y - geometry.hole + 2,
                                              width: geometry.hole * 2 - 4, height: geometry.hole * 2 - 4))
            context.fill(hole, with: .color(.primary.opacity(0.06)))
        }
    }

    /// When something is under the pointer: which arcs stay bright (it and everything inside it).
    private func highlightTest(_ hovered: Browser.Hover?) -> ((SunArc) -> Bool)? {
        switch hovered {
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

/// The text in the middle of the rings: what is under the pointer, else the selected item, else the folder in the center.
private struct CenterLabel: View {
    @Environment(Browser.self) private var browser
    @Environment(ScanModel.self) private var model
    /// The item to name; nil names the folder in the center.
    let shown: Browser.Hover?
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
            Text(model.state == .scanning ? formatBytes(size) : sizeText(size))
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
        switch shown {
        case .node(let node): node.name
        case .smaller(_, _, let count): count == 1 ? "1 smaller item" : "\(count.formatted()) smaller items"
        case nil: focus?.name ?? ""
        }
    }

    private var size: Int64 {
        switch shown {
        case .node(let node): node.size
        case .smaller(_, let size, _): size
        case nil: focus?.size ?? 0
        }
    }

    private var detail: String? {
        guard let focus else { return nil }
        if shown == nil {
            let files = focus.fileCount
            if files == 0 { return model.state == .scanning || focus.children.isEmpty ? nil : "No files" }
            return files == 1 ? "1 file" : "\(files.formatted()) files"
        }
        guard focus.size > 0, size > 0 else { return nil }
        let share = Double(size) / Double(focus.size)
        return share.formatted(.percent.precision(.fractionLength(share < 0.1 ? 1 : 0)))
    }
}

/// Bytes in the same units Finder uses, always as a number ("0 KB", never "Zero KB").
func formatBytes(_ count: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    formatter.allowsNonnumericFormatting = false
    return formatter.string(fromByteCount: count)
}

/// An item's size as it reads next to its name: "Empty" when it holds nothing.
func sizeText(_ count: Int64) -> String {
    count == 0 ? "Empty" : formatBytes(count)
}

/// Catches a right-click (or Control-click) on the chart, so its menu is built for what is drawn under the
/// pointer at that moment. Every other click and all hovering pass through to the chart.
private struct RightClickCatcher: NSViewRepresentable {
    let menu: (CGPoint) -> NSMenu?

    func makeNSView(context: Context) -> CatcherView { CatcherView() }
    func updateNSView(_ view: CatcherView, context: Context) { view.menuAt = menu }

    final class CatcherView: NSView {
        var menuAt: ((CGPoint) -> NSMenu?)?
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            let opensMenu = event.type == .rightMouseDown
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            return opensMenu ? super.hitTest(point) : nil
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            menuAt?(convert(event.locationInWindow, from: nil))
        }
    }
}

/// Tells the chart when its window becomes key or stops being key (also when the app goes to the
/// background), with where the pointer is in the chart's own coordinates when it is over it.
private struct KeyWindowWatcher: NSViewRepresentable {
    let changed: (Bool, CGPoint?) -> Void

    func makeNSView(context: Context) -> WatcherView { WatcherView() }
    func updateNSView(_ view: WatcherView, context: Context) { view.changed = changed }

    final class WatcherView: NSView {
        var changed: ((Bool, CGPoint?) -> Void)?
        private var observers: [NSObjectProtocol] = []
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { changed?(false, nil); return }
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                    [weak self] _ in MainActor.assumeIsolated { self?.report() }
                })
            }
            DispatchQueue.main.async { [weak self] in self?.report() }
        }

        private func report() {
            guard let window else { return }
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            changed?(window.isKeyWindow, bounds.contains(point) ? point : nil)
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}

/// A menu item that runs a closure: the chart menu's copies of `ItemActions`.
private final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, enabled: Bool = true, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        isEnabled = enabled
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { run() }
}
