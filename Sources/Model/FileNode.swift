import Foundation

/// One file or folder in a scanned tree.
///
/// Threading: a node reachable from `ScanModel.root` is read and changed only on the main actor.
/// The scanner builds subtrees on its own threads and hands each one over only when it is finished,
/// so the view never needs a lock.
///
/// Kept small on purpose (about 80 bytes plus the name): no stored URL or path; `url` walks up the parents.
final class FileNode: Identifiable, @unchecked Sendable {
    let name: String
    let isDirectory: Bool
    /// Bytes on disk (allocated size). A folder is the sum of its children.
    private(set) var size: Int64
    private(set) var children: [FileNode] = []
    private(set) weak var parent: FileNode?
    /// Only the root stores where it lives; every other node builds its path from its parents.
    private let basePath: String?
    private var files: Int32

    enum Status: UInt8, Sendable {
        /// Measured, or a file.
        case scanned
        /// A protected folder the scan left closed. Its size is 0 until it is scanned on request.
        case notScanned
        /// A folder that could not be opened or read. It counts as empty.
        case unreadable
    }

    private(set) var status: Status = .scanned

    /// Files (not folders) at or below this node.
    var fileCount: Int { Int(files) }

    var url: URL { URL(fileURLWithPath: path, isDirectory: isDirectory) }

    var path: String {
        if let basePath { return basePath }
        guard let parent else { return "/" + name }
        let base = parent.path
        return base.hasSuffix("/") ? base + name : base + "/" + name
    }

    /// The topmost node this one hangs from (itself when it has no parent).
    var topmost: FileNode {
        var node = self
        while let up = node.parent { node = up }
        return node
    }

    /// A root node for a scan of `url`.
    init(root url: URL) {
        let path = url.path
        name = path == "/" ? "/" : url.lastPathComponent
        isDirectory = true
        size = 0
        files = 0
        basePath = path
    }

    init(name: String, isDirectory: Bool, size: Int64) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        files = isDirectory ? 0 : 1
        basePath = nil
    }

    // MARK: Editing (main actor, on a live tree)

    /// Takes `child` out of this folder and shrinks every folder above it.
    func remove(_ child: FileNode) {
        guard let i = children.firstIndex(where: { $0 === child }) else { return }
        children.remove(at: i)
        child.parent = nil
        addUpChain(size: -child.size, files: -child.files)
    }

    /// Puts `child` back in this folder at its biggest-first place and grows every folder above it.
    func insert(_ child: FileNode) {
        let i = FileNode.insertionIndex(for: child.size, in: children.map(\.size))
        children.insert(child, at: i)
        child.parent = self
        addUpChain(size: child.size, files: child.files)
    }

    private func addUpChain(size delta: Int64, files fileDelta: Int32) {
        var node: FileNode? = self
        while let n = node {
            n.size += delta
            n.files += fileDelta
            node = n.parent
        }
    }

    /// Where a child of `size` goes in `sizes` (sorted biggest first) so the order holds.
    static func insertionIndex(for size: Int64, in sizes: [Int64]) -> Int {
        var low = 0, high = sizes.count
        while low < high {
            let mid = (low + high) / 2
            if sizes[mid] >= size { low = mid + 1 } else { high = mid }
        }
        return low
    }

    // MARK: Building (scanner thread, or main actor for a root's top level)

    /// Sets the children of a folder that is being built. Sizes are totalled later by `finish()`.
    func setChildren(_ nodes: [FileNode]) {
        for node in nodes { node.parent = self }
        children = nodes
    }

    /// Totals this folder from its children and sorts them biggest first.
    func finish() {
        var total: Int64 = 0, count: Int32 = 0
        for child in children { total += child.size; count += child.files }
        size = total
        files = count
        children.sort { $0.size > $1.size }
    }

    /// Shows a running size for a folder whose scan has not finished.
    func setProgress(size: Int64, files: Int) {
        self.size = size
        self.files = Int32(clamping: files)
    }

    /// Takes over the finished children and totals of `other`, a copy of this folder built off the main thread.
    func adopt(_ other: FileNode) {
        setChildren(other.children)
        other.children = []
        size = other.size
        files = other.files
        status = other.status
    }

    /// Marks a folder the scanner did not open (scanner thread, before the node is handed over; or main actor).
    func mark(_ status: Status) {
        self.status = status
    }

    /// Takes over `other`, this folder measured on request: its children and totals, a scanned status,
    /// and the change in size for every folder above, keeping this folder's place biggest first.
    func fill(from other: FileNode) {
        let up = parent
        up?.remove(self)
        adopt(other)
        status = .scanned
        up?.insert(self)
    }
}
