import AppKit
import Observation

/// Scans a folder into a `FileNode` tree, keeps it current while the scan runs,
/// and moves items to the Trash with undo.
@MainActor @Observable final class ScanModel {
    enum State: Equatable {
        case idle
        case scanning
        case done
        case failed(String)
    }

    private(set) var root: FileNode?
    private(set) var state: State = .idle
    private(set) var scannedCount = 0
    private(set) var currentPath = ""
    /// Folders the scan could not read (permission denied), which count as empty, plus single entries it could not read.
    private(set) var unreadableCount = 0
    /// Bumps whenever the tree changes, at most about 5 times a second during a scan.
    private(set) var revision = 0
    /// Size and free space, in bytes, of the volume that holds the root.
    private(set) var volumeTotal: Int64 = 0
    private(set) var volumeFree: Int64 = 0

    var canUndoTrash: Bool { !trashed.isEmpty }
    var lastTrashedName: String? { trashed.last?.node.name }

    @ObservationIgnored private var job: ScanJob?
    @ObservationIgnored private var poller: Task<Void, Never>?
    /// The root's direct children, in the order the scanner reported them.
    @ObservationIgnored private var topLevel: [FileNode] = []
    /// Top-level folders still being scanned.
    @ObservationIgnored private var pending: Set<ObjectIdentifier> = []
    /// Observed, so `canUndoTrash` and `lastTrashedName` tell views when the undo stack fills or empties.
    private var trashed: [Trashed] = []

    private struct Trashed {
        let node: FileNode
        let original: URL
        let inTrash: URL
    }

    /// How often a running scan shows its progress.
    static let refreshInterval: Duration = .milliseconds(200)

    /// Starts scanning `url`, stopping any scan already running.
    func scan(_ url: URL) {
        cancel()
        let rootURL = url.standardizedFileURL.resolvingSymlinksInPath()
        let job = ScanJob(rootPath: rootURL.path)
        self.job = job
        root = FileNode(root: rootURL)
        topLevel = []
        pending = []
        scannedCount = 0
        unreadableCount = 0
        currentPath = rootURL.path
        state = .scanning
        revision += 1
        readVolumeSpace(of: rootURL)

        DispatchQueue.global(qos: .userInitiated).async { job.run() }
        poller = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.refreshInterval)
                guard let self, self.job === job, !Task.isCancelled else { return }
                if self.apply(job.take()) { return }
            }
        }
    }

    /// Stops a running scan. What was measured so far stays on screen.
    func cancel() {
        job?.cancel()
        job = nil
        poller?.cancel()
        poller = nil
        pending = []
        if state == .scanning { state = .idle }
    }

    /// Moves `node` to the Trash and takes it out of the tree. `undoTrash()` puts it back.
    func trash(_ node: FileNode) throws {
        if let refusal = TrashRules.refusal(for: node, root: root, pending: pending) { throw refusal }
        guard let parent = node.parent else { throw SliceError(message: "\(node.name) is no longer in this scan.") }
        let original = node.url
        // Limit: a file swapped for another of the same name and kind since the scan is not detected.
        if let refusal = TrashRules.diskRefusal(for: node, onDisk: Self.kind(at: original.path)) { throw refusal }
        var inTrash: NSURL?
        do {
            try FileManager.default.trashItem(at: original, resultingItemURL: &inTrash)
        } catch {
            throw SliceError(message: "Couldn't move \(node.name) to the Trash. \(error.localizedDescription)")
        }
        parent.remove(node)
        revision += 1
        guard let inTrash = inTrash as URL? else {
            throw SliceError(message: "Moved \(node.name) to the Trash, but Slice can't undo this one. Put it back from the Trash in Finder.")
        }
        trashed.append(Trashed(node: node, original: original, inTrash: inTrash))
    }

    /// Puts the most recently trashed item back where it was, on disk and in the tree.
    /// If it can't go back, the undo is kept so it can be tried again.
    func undoTrash() throws {
        guard let last = trashed.last else { return }
        guard Self.kind(at: last.inTrash.path) != nil else {
            // Nothing left to put back, so keeping the entry would block every older undo.
            trashed.removeLast()
            throw SliceError(message: "Couldn't put back \(last.node.name). It is no longer in the Trash.")
        }
        // Never overwrite: something with this name may have been made in the old place since.
        guard Self.kind(at: last.original.path) == nil else {
            throw SliceError(message: "Couldn't put back \(last.node.name). Something with that name is already in its old place.")
        }
        // If its old folder is gone, make it again so this undo does not block every older one.
        let folder = last.original.deletingLastPathComponent()
        do {
            if Self.kind(at: folder.path) == nil {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try FileManager.default.moveItem(at: last.inTrash, to: last.original)
        } catch {
            throw SliceError(message: "Couldn't put back \(last.node.name) into \(folder.path). It is still in the Trash.")
        }
        trashed.removeLast()
        // The tree may be from a newer scan, so find the old folder by path. If this tree does not show it,
        // the item is back on disk only.
        // Limit: the subtree keeps the sizes measured before the trash; Scan Again picks up later changes.
        if let folder = TrashRules.putBackFolder(for: last.original.path, root: root, pending: pending,
                                                 scanning: state == .scanning) {
            folder.insert(last.node)
            revision += 1
        }
    }

    func reveal(_ node: FileNode) {
        NSWorkspace.shared.activateFileViewerSelecting([node.url])
    }

    // MARK: Private

    /// Applies one batch of scan results. Returns true when the scan has ended.
    private func apply(_ update: ScanJob.Update) -> Bool {
        guard let root else { return true }
        if let nodes = update.topLevel {
            topLevel = nodes
            root.setChildren(nodes)
            pending = Set(nodes.filter(\.isDirectory).map(ObjectIdentifier.init))
        }
        for (index, copy) in update.finished where index < topLevel.count {
            topLevel[index].adopt(copy)
            pending.remove(ObjectIdentifier(topLevel[index]))
        }
        for (index, total) in update.progress where index < topLevel.count {
            let node = topLevel[index]
            if pending.contains(ObjectIdentifier(node)) { node.setProgress(size: total.size, files: total.files) }
        }
        scannedCount = update.scannedCount
        unreadableCount = update.unreadableCount
        currentPath = update.currentPath

        switch update.outcome {
        case nil:
            root.setProgress(size: root.children.reduce(0) { $0 + $1.size },
                             files: root.children.reduce(0) { $0 + $1.fileCount })
        case .done:
            root.finish()
            state = .done
        case .failed(let error):
            self.root = nil
            state = .failed(error.message)
        case .cancelled:
            break
        }
        revision += 1
        if update.outcome != nil {
            job = nil
            poller = nil
            pending = []
            return true
        }
        return false
    }

    /// What is at `path` now, without following symlinks; nil when nothing is there.
    private static func kind(at path: String) -> TrashRules.DiskKind? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT == S_IFDIR ? .folder : .notFolder
    }

    private func readVolumeSpace(of url: URL) {
        let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        volumeTotal = Int64(values?.volumeTotalCapacity ?? 0)
        volumeFree = values?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}
