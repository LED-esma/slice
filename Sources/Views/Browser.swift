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
    var selected: FileNode?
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

    init(model: ScanModel) { self.model = model }

    /// The folder in the center: the zoomed folder while it belongs to the current scan, else the root.
    var focus: FileNode? {
        if let focusNode, let root = model.root, focusNode.topmost === root { return focusNode }
        return model.root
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
        let key: [AnyHashable] = [ObjectIdentifier(focus), model.revision, model.state == .scanning]
        if let cache, cache.key == key { return (cache.arcs, cache.tones) }
        let arcs = SunburstLayout.arcs(base: focus, isMeasuring: isMeasuring)
        var tones: [ObjectIdentifier: Tone] = [:]
        for arc in arcs where arc.depth == 0 {
            if let node = arc.node { tones[ObjectIdentifier(node)] = arc.tone }
        }
        cache = (key, arcs, tones)
        return (arcs, tones)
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

    func scanAgain() {
        if let url = model.root?.url { scan(url) }
    }

    private func scan(_ url: URL) {
        dismissNotice()
        selected = nil
        hovered = nil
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
