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
    /// Protected folders the scan left closed (status `.notScanned`).
    private(set) var notScannedCount = 0
    /// A hint only (see `checkFullDiskAccess`). When true, nothing is left closed.
    private(set) var hasFullDiskAccess = false
    /// Where a scan can start: the startup disk, the home folder, other local volumes. `refreshPlaces()` fills it.
    private(set) var places: [Place] = []
    /// Folders being scanned on request.
    private var measuring: Set<ObjectIdentifier> = []

    var canUndoTrash: Bool { !trashed.isEmpty }
    var lastTrashedName: String? { trashed.last?.node.name }

    /// Prints every folder the scanner opens to stderr (`--trace-opens`).
    @ObservationIgnored let traceOpens: Bool
    /// Nil means the real list for this user, read when each scan starts.
    @ObservationIgnored private let protectedList: ProtectedFolders?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let probe: (() -> Bool)?
    /// The protected folders of the current scan, minus those the user allowed.
    @ObservationIgnored private var scanProtected = ProtectedFolders.none
    /// Protected folders scanned on request in this session, volumes included.
    @ObservationIgnored private var sessionAllowed: Set<String> = []
    /// Scans of single folders the user asked for, by node.
    @ObservationIgnored private var onRequest: [ObjectIdentifier: (job: ScanJob, poller: Task<Void, Never>)] = [:]
    @ObservationIgnored private var job: ScanJob?
    @ObservationIgnored private var poller: Task<Void, Never>?
    /// The root's direct children, in the order the scanner reported them.
    @ObservationIgnored private var topLevel: [FileNode] = []
    /// Top-level folders still being scanned.
    @ObservationIgnored private var pending: Set<ObjectIdentifier> = []
    /// The last answer of `notScannedFolders()`, by root and revision.
    @ObservationIgnored private var notScannedCache: NotScannedCache?
    /// Weak: a new scan's root could reuse a freed root's address, so the root itself is compared.
    private struct NotScannedCache {
        weak var root: FileNode?
        let revision: Int
        let folders: [FileNode]
    }
    /// Observed, so `canUndoTrash` and `lastTrashedName` tell views when the undo stack fills or empties.
    private var trashed: [Trashed] = []

    private struct Trashed {
        let node: FileNode
        let original: URL
        let inTrash: URL
    }

    /// How often a running scan shows its progress.
    static let refreshInterval: Duration = .milliseconds(200)

    /// Tests pass their own protected folders, saved settings and Full Disk Access answer, so they never
    /// touch the real ones. The app uses the defaults.
    init(protected: ProtectedFolders? = nil, defaults: UserDefaults = .standard,
         fullDiskAccessProbe: (() -> Bool)? = nil, traceOpens: Bool = false) {
        protectedList = protected
        self.defaults = defaults
        probe = fullDiskAccessProbe
        self.traceOpens = traceOpens
    }

    /// Starts scanning `url`, stopping any scan already running.
    func scan(_ url: URL) {
        cancel()
        let rootURL = Self.onDiskSpelling(url.standardizedFileURL)
        scanProtected = protectedFolders(below: rootURL.path)
        let job = ScanJob(rootPath: rootURL.path, protected: scanProtected, traceOpens: traceOpens)
        self.job = job
        root = FileNode(root: rootURL)
        topLevel = []
        pending = []
        scannedCount = 0
        unreadableCount = 0
        notScannedCount = 0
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

    /// Stops a running scan, and any folder being scanned on request. What was measured so far stays on screen.
    func cancel() {
        job?.cancel()
        job = nil
        poller?.cancel()
        poller = nil
        pending = []
        for request in onRequest.values {
            request.job.cancel()
            request.poller.cancel()
        }
        onRequest = [:]
        measuring = []
        if state == .scanning { state = .idle }
    }

    /// Scans one folder the scan left closed (or could not read), because the user asked for it.
    /// macOS may show its dialog for that folder now. While it runs, `isMeasuring(node)` is true.
    /// When it is done the folder is filled in place; if it can't be read it becomes `.unreadable`.
    /// Throws while a full scan runs.
    func scanDeferred(_ node: FileNode) throws {
        if let refusal = AllowedFolders.refusal(for: node, root: root, scanning: state == .scanning) { throw refusal }
        let id = ObjectIdentifier(node)
        guard node.status != .scanned, onRequest[id] == nil else { return }
        // Limit: this scan keeps its own list of hard links, so a file hard-linked both inside and outside
        // this folder counts twice until the next full scan.
        let job = ScanJob(rootPath: node.path, protected: scanProtected, traceOpens: traceOpens)
        measuring.insert(id)
        DispatchQueue.global(qos: .userInitiated).async { job.run() }
        let poller = Task { [weak self] in
            var topLevel: [FileNode] = []
            var finished: [(index: Int, node: FileNode)] = []
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.refreshInterval)
                guard let self, self.onRequest[id]?.job === job, !Task.isCancelled else { return }
                let update = job.take()
                if let nodes = update.topLevel { topLevel = nodes }
                finished += update.finished
                guard update.outcome != nil else { continue }
                self.endRequest(node, update: update, topLevel: topLevel, finished: finished)
                return
            }
        }
        onRequest[id] = (job, poller)
    }

    /// Whether `node` is being scanned on request.
    func isMeasuring(_ node: FileNode) -> Bool {
        measuring.contains(ObjectIdentifier(node))
    }

    /// Every folder in the current tree the scan left closed, at any depth, in path order.
    /// Worked out again only when the tree changes.
    func notScannedFolders() -> [FileNode] {
        guard let root else { return [] }
        if let notScannedCache, notScannedCache.root === root, notScannedCache.revision == revision {
            return notScannedCache.folders
        }
        var found: [FileNode] = []
        var stack = [root]
        while let folder = stack.popLast() {
            for child in folder.children where child.isDirectory {
                if child.status == .notScanned { found.append(child) } else { stack.append(child) }
            }
        }
        let paths = found.map(\.path)
        let sorted = zip(found, paths).sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }.map(\.0)
        notScannedCache = NotScannedCache(root: root, revision: revision, folders: sorted)
        return sorted
    }

    /// Reads the Full Disk Access hint again. Called at launch and when a scan that could leave folders closed starts.
    func checkFullDiskAccess() {
        hasFullDiskAccess = probe?() ?? Self.probeFullDiskAccess(trace: traceOpens)
    }

    /// Opens Privacy & Security > Full Disk Access in System Settings. Returns false when macOS would not open it.
    /// Limit: on the newest macOS this link may stop at Privacy & Security, so the window names the pane in words too.
    func openFullDiskAccessSettings() -> Bool {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") else { return false }
        return NSWorkspace.shared.open(url)
    }

    /// Lists the places a scan can start from again.
    func refreshPlaces() {
        places = Places.list(volumes: Places.mountedVolumes(), home: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// Moves `node` to the Trash and takes it out of the tree. `undoTrash()` puts it back.
    func trash(_ node: FileNode) throws {
        if let refusal = TrashRules.refusal(for: node, root: root, pending: pending.union(measuring)) { throw refusal }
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
        if let folder = TrashRules.putBackFolder(for: last.original.path, root: root, pending: pending.union(measuring),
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
            pending = Set(nodes.filter { $0.isDirectory && $0.status != .notScanned }.map(ObjectIdentifier.init))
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
        notScannedCount = update.notScannedCount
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

    /// Puts the result of a scan on request into the tree.
    private func endRequest(_ node: FileNode, update: ScanJob.Update, topLevel: [FileNode],
                            finished: [(index: Int, node: FileNode)]) {
        onRequest[ObjectIdentifier(node)] = nil
        measuring.remove(ObjectIdentifier(node))
        // Trashed, or replaced by a new scan, while it was measured.
        guard let root, node.topmost === root else { return }
        let was = node.status
        switch update.outcome {
        case .done:
            for (index, copy) in finished where index < topLevel.count { topLevel[index].adopt(copy) }
            let measured = FileNode(name: node.name, isDirectory: true, size: 0)
            measured.setChildren(topLevel)
            measured.finish()
            node.fill(from: measured)
            scannedCount += update.scannedCount
            unreadableCount += update.unreadableCount + (was == .unreadable ? -1 : 0)
            notScannedCount += update.notScannedCount
            if was == .notScanned { remember(node.path) }
        case .failed:
            guard was == .notScanned else { return }
            node.mark(.unreadable)
            unreadableCount += 1
        case .cancelled, nil:
            return
        }
        if was == .notScanned { notScannedCount -= 1 }
        revision += 1
    }

    /// Records that the user scanned the protected folder at `path`, so later scans enter it without asking.
    /// A folder is saved for good; a volume counts for this session only.
    private func remember(_ path: String) {
        sessionAllowed.insert(path)
        scanProtected.allowed.insert(path)
        guard scanProtected.canRemember(path) else { return }
        var saved = AllowedFolders.read(defaults.object(forKey: AllowedFolders.key))
        saved.insert(path)
        defaults.set(saved.sorted(), forKey: AllowedFolders.key)
    }

    /// The protected folders a scan of `root` must leave closed: none when it can't reach any, when the root
    /// is one of them or inside one, or with Full Disk Access.
    private func protectedFolders(below root: String) -> ProtectedFolders {
        var list = protectedList ?? ProtectedFolders.standard(
            home: FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path,
            volumes: Places.guardedVolumePaths(Places.mountedVolumes(readingCapacity: false)))
        guard list.mayDefer(below: root), !list.encloses(root) else { return .none }
        checkFullDiskAccess()
        if hasFullDiskAccess { return .none }
        // A volume path saved by an earlier build is ignored too.
        let saved = AllowedFolders.read(defaults.object(forKey: AllowedFolders.key)).filter(list.canRemember)
        list.allowed = saved.union(sessionAllowed)
        return list
    }

    /// `url` spelled the way the disk spells it, so a path typed in another case still matches protected folders.
    /// Only the root, which the user chose, is looked up; then symlinks are resolved as before (/private/tmp stays /tmp).
    /// A path that does not exist is kept as it is, so the scan can say so.
    private static func onDiskSpelling(_ url: URL) -> URL {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(url.path, &buffer) != nil else { return url.resolvingSymlinksInPath() }
        return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath()
    }

    /// A hint, not a fact: Apple offers no API for this. Opens a folder that only Full Disk Access unlocks:
    /// success means yes, a permission error means no, missing means unknown and reads as no.
    /// macOS refuses these folders silently, with no dialog.
    private nonisolated static func probeFullDiskAccess(trace: Bool) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for path in [home + "/Library/Safari", home + "/Library/Mail"] {
            if trace { FileHandle.standardError.write(Data("Slice probes \(path)\n".utf8)) }
            let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            if fd >= 0 {
                close(fd)
                return true
            }
            if errno == EPERM || errno == EACCES { return false }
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
        let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                                                       .volumeAvailableCapacityKey])
        volumeTotal = Int64(values?.volumeTotalCapacity ?? 0)
        // Disks other than the startup disk often report nothing for "important usage": use the plain figure.
        let important = values?.volumeAvailableCapacityForImportantUsage ?? 0
        volumeFree = important > 0 ? important : Int64(values?.volumeAvailableCapacity ?? 0)
    }
}
