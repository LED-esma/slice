import AppKit
import Observation

/// What the window shows: which folder is in the center, what is selected or under the pointer,
/// and the actions the menus, the chart and the list share.
@MainActor @Observable final class Browser {
    /// Something under the pointer, in the chart or the list.
    enum Hover: Equatable {
        case node(FileNode)
        case smaller(owner: FileNode, size: Int64, count: Int)

        static func == (a: Hover, b: Hover) -> Bool {
            switch (a, b) {
            case (.node(let x), .node(let y)): x === y
            case (.smaller(let x, _, _), .smaller(let y, _, _)): x === y
            default: false
            }
        }
    }

    enum Notice: Equatable {
        case trashed(String)
        case failed(String)
    }

    let model: ScanModel
    private var focusNode: FileNode?
    private var selectedNode: FileNode?
    /// The selected item. After Scan Again it is the item at the same path in the new tree, once that arrives.
    var selected: FileNode? {
        get { selectedNode ?? kept.flatMap { _ in keptPlaces().selected } }
        set { selectedNode = newValue; kept?.selected = nil }
    }
    var hovered: Hover? {
        didSet {
            hoveredCopy = hovered
            guard hovered != oldValue else { return }
            if case .node(let node) = oldValue { marks[ObjectIdentifier(node)]?.on = false }
            if case .node(let node) = hovered { marks[ObjectIdentifier(node)]?.on = true }
        }
    }
    private(set) var notice: Notice?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var cache: (key: [AnyHashable], arcs: [SunArc], tones: [ObjectIdentifier: Tone])?
    /// One hover flag per list row, so a hover change redraws the two rows it touches and not the list.
    /// Copy of `hovered` that the list body can read without subscribing to it.
    @ObservationIgnored private var hoveredCopy: Hover?
    @ObservationIgnored private var marks: [ObjectIdentifier: HoverMark] = [:]
    /// Every item's color for the whole session, by path.
    @ObservationIgnored private let colors = ColorBook()
    /// Where Scan Again was pressed: the zoomed folder and the selection, found again by path in the new tree.
    private var kept: (focus: String?, selected: String?)?
    @ObservationIgnored private var keptCache: (key: [AnyHashable], focus: FileNode?, selected: FileNode?)?
    /// The list row under the pointer, even while hover does not count. Taken up when the window becomes key.
    @ObservationIgnored private var rowUnderPointer: FileNode?

    /// Hover counts only while the window is key: a covered or background window does not follow the pointer.
    @ObservationIgnored var windowIsKey = false {
        didSet {
            guard windowIsKey != oldValue else { return }
            // The row may have been trashed while the window was not key.
            if let row = rowUnderPointer, focus?.children.contains(where: { $0 === row }) != true { rowUnderPointer = nil }
            hovered = windowIsKey ? rowUnderPointer.map(Hover.node) : nil
        }
    }

    init(model: ScanModel) { self.model = model }

    /// The folder in the center: the zoomed folder while it belongs to the current scan, else the root.
    var focus: FileNode? {
        if let focusNode, let root = model.root, focusNode.topmost === root { return focusNode }
        if kept != nil, let found = keptPlaces().focus { return found }
        return model.root
    }

    /// The kept folder and selection in the current tree, looked up once per change of tree.
    private func keptPlaces() -> (focus: FileNode?, selected: FileNode?) {
        guard let kept, let root = model.root else { return (nil, nil) }
        let scanning = model.state == .scanning
        let key: [AnyHashable] = [ObjectIdentifier(root), model.revision, scanning]
        if let keptCache, keptCache.key == key { return (keptCache.focus, keptCache.selected) }
        // While the scan runs, stay as deep along the kept path as the new tree already reaches.
        let found = (focus: kept.focus.flatMap { Browser.node(at: $0, in: root, orDeepestFound: scanning) },
                     selected: kept.selected.flatMap { Browser.node(at: $0, in: root) })
        keptCache = (key, found.focus, found.selected)
        return found
    }

    /// The node at `path` in the tree under `root`, if the scan has reached it. With `orDeepestFound`,
    /// the deepest folder on that path the tree has so far (at least `root`).
    static func node(at path: String, in root: FileNode, orDeepestFound: Bool = false) -> FileNode? {
        let base = root.path
        guard path.hasPrefix(base) else { return nil }
        var node = root
        for name in path.dropFirst(base.count).split(separator: "/") {
            guard let child = node.children.first(where: { $0.name == name }) else {
                return orDeepestFound ? node : nil
            }
            node = child
        }
        return node
    }

    var canGoUp: Bool { focus?.parent != nil && focus !== model.root }

    /// What the menu bar acts on: the selected item, while it sits inside the folder in the center.
    /// The chart always marks it and names it in the middle.
    var target: FileNode? { SunburstLayout.target(selected: selected, focus: focus) }

    /// A top-level folder whose size is still being counted.
    func isMeasuring(_ node: FileNode) -> Bool {
        model.state == .scanning && node.isDirectory && node.children.isEmpty
            && node.parent != nil && node.parent === model.root
    }

    /// Arcs for the folder in the center, worked out once per change of folder or tree.
    func arcs() -> [SunArc] { layout().arcs }

    /// The colors of the drawn direct children of the folder in the center, worked out with the arcs.
    func tones() -> [ObjectIdentifier: Tone] { layout().tones }

    private func layout() -> (arcs: [SunArc], tones: [ObjectIdentifier: Tone]) {
        guard let focus else { return ([], [:]) }
        // Colors last for one scanned folder: Scan Again keeps them, another folder starts over.
        if let root = model.root { colors.startSession(root: root.path) }
        let key: [AnyHashable] = [ObjectIdentifier(focus), model.revision, model.state == .scanning]
        if let cache, cache.key == key { return (cache.arcs, cache.tones) }
        let arcs = SunburstLayout.arcs(base: focus, isMeasuring: isMeasuring, colors: colors,
                                       remember: model.state != .scanning)
        var tones: [ObjectIdentifier: Tone] = [:]
        for arc in arcs where arc.depth == 0 {
            if let node = arc.node { tones[ObjectIdentifier(node)] = arc.tone }
        }
        cache = (key, arcs, tones)
        return (arcs, tones)
    }

    /// The pointer went into or out of a list row.
    func pointer(inRow node: FileNode, inside: Bool) {
        if inside {
            rowUnderPointer = node
            if windowIsKey { hovered = .node(node) }
        } else if rowUnderPointer === node {
            rowUnderPointer = nil
            if hovered == .node(node) { hovered = nil }
        }
    }

    /// Arcs for a zoom between `base` and `detail`, colored like every other layout.
    func zoomArcs(base: FileNode, detail: FileNode) -> [SunArc] {
        SunburstLayout.arcs(base: base, detail: detail, isMeasuring: isMeasuring, colors: colors,
                            remember: model.state != .scanning)
    }

    /// The hover flag for one list row.
    func hoverMark(for node: FileNode) -> HoverMark {
        let id = ObjectIdentifier(node)
        if let mark = marks[id] { return mark }
        let mark = HoverMark()
        mark.on = hoveredCopy == .node(node)
        marks[id] = mark
        return mark
    }

    // MARK: Moving around

    func canZoom(into node: FileNode) -> Bool {
        node.isDirectory && node !== focus && !isMeasuring(node)
            && SunburstLayout.generations(from: model.root ?? node, to: node) != nil
    }

    func zoom(into node: FileNode) {
        guard canZoom(into: node) else { return }
        let goingUp = focus.map { SunburstLayout.generations(from: node, to: $0) != nil } ?? false
        let from = focus
        focusNode = node
        kept = nil
        hovered = nil
        marks = [:]
        // Going up selects the folder you came from, the way Finder does.
        if goingUp, var child = from {
            while let parent = child.parent, parent !== node { child = parent }
            selected = child
        } else {
            selected = nil
        }
    }

    func goUp() {
        if canGoUp, let parent = focus?.parent { zoom(into: parent) }
    }

    // MARK: Actions

    func reveal(_ node: FileNode) {
        guard node.topmost === model.root else { return }
        model.reveal(node)
    }

    func canTrash(_ node: FileNode) -> Bool {
        node !== model.root && node.topmost === model.root && !isMeasuring(node)
    }

    func trash(_ node: FileNode) {
        do {
            try model.trash(node)
            if let selected, selected === node || SunburstLayout.generations(from: node, to: selected) != nil {
                self.selected = nil
            }
            hovered = nil
            show(.trashed(node.name), for: .seconds(6))
        } catch {
            show(.failed((error as? SliceError)?.message ?? error.localizedDescription), for: .seconds(8))
        }
    }

    func undo() {
        do {
            try model.undoTrash()
            dismissNotice()
        } catch {
            show(.failed((error as? SliceError)?.message ?? error.localizedDescription), for: .seconds(8))
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan"
        panel.directoryURL = model.root?.url
        guard panel.runModal() == .OK, let url = panel.url else { return }
        scan(url)
    }

    /// Scans the same folder again, staying zoomed where you were with the same item selected
    /// once the new tree has them; otherwise the scanned folder is shown.
    func scanAgain() {
        guard let url = model.root?.url else { return }
        let place = (focus: focus.flatMap { $0 === model.root ? nil : $0.path }, selected: selected?.path)
        scan(url)
        kept = place
    }

    private func scan(_ url: URL) {
        dismissNotice()
        kept = nil
        keptCache = nil
        selected = nil
        hovered = nil
        rowUnderPointer = nil
        marks = [:]
        focusNode = nil
        model.scan(url)
    }

    func dismissNotice() {
        noticeTask?.cancel()
        notice = nil
    }

    private func show(_ notice: Notice, for duration: Duration) {
        noticeTask?.cancel()
        self.notice = notice
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }
}

/// Whether the pointer is over one list row's item, in the list or in the chart.
@MainActor @Observable final class HoverMark {
    var on = false
}
