import Darwin
import Foundation

/// One scan of one folder, run on background threads.
///
/// The main actor polls it with `take()`. The job never touches nodes the main actor can see: each
/// top-level folder is built as a private copy and handed over whole when it is finished.
final class ScanJob: @unchecked Sendable {
    enum Outcome: Equatable { case done, failed(SliceError), cancelled }

    /// What changed since the last `take()`.
    struct Update {
        /// The root's direct children, delivered once. Folders among them start empty.
        var topLevel: [FileNode]?
        /// Finished copies of top-level folders, by index into `topLevel`.
        var finished: [(index: Int, node: FileNode)] = []
        /// Running totals of top-level folders still being scanned, by index.
        var progress: [Int: (size: Int64, files: Int)] = [:]
        var scannedCount = 0
        var unreadableCount = 0
        /// Protected folders left closed and marked "not scanned".
        var notScannedCount = 0
        var currentPath = ""
        var outcome: Outcome?
    }

    let rootPath: String
    private let protected: ProtectedFolders
    private let traceOpens: Bool

    private let lock = NSLock()
    private var cancelled = false
    private var pending = Update()
    private var progress: [Int: (size: Int64, files: Int)] = [:]
    private var outcome: Outcome?
    private var opened: [String] = []

    private let linkLock = NSLock()
    private var seenLinks = Set<HardLinkKey>()
    private var rules = ScanRules(devices: [], skipped: [])

    /// `protected` folders below the root are left closed. With `traceOpens`, every folder opened is
    /// printed to stderr and kept in `openedPaths`.
    init(rootPath: String, protected: ProtectedFolders = .none, traceOpens: Bool = false) {
        self.rootPath = rootPath
        self.protected = protected
        self.traceOpens = traceOpens
    }

    /// Every folder this job opened, in order. Recorded only with `traceOpens`.
    var openedPaths: [String] { lock.withLock { opened } }

    func cancel() { lock.withLock { cancelled = true } }

    var isCancelled: Bool { lock.withLock { cancelled } }

    /// True once `run()` has returned.
    var hasStopped: Bool { lock.withLock { outcome != nil } }

    /// Takes everything reported since the last call.
    func take() -> Update {
        lock.withLock {
            var update = pending
            update.progress = progress
            update.outcome = outcome
            pending.topLevel = nil
            pending.finished = []
            return update
        }
    }

    /// Scans the whole tree. Blocks until done or cancelled; call it off the main thread.
    func run() {
        let result = walkRoot()
        lock.withLock { outcome = cancelled ? .cancelled : result }
    }

    private func walkRoot() -> Outcome {
        // A scan must never download iCloud-only files; this setting is process-wide, so it covers every worker thread.
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)

        var info = stat()
        guard stat(rootPath, &info) == 0 else { return .failed(.cannotScan(rootPath, errno: errno)) }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            return .failed(.notAFolder(rootPath))
        }
        var dataDevice: Int32?
        if rootPath == "/" {
            var data = stat()
            if stat("/System/Volumes/Data", &data) == 0 { dataDevice = data.st_dev }
        }
        rules = ScanRules.forRoot(rootPath, rootDevice: info.st_dev, dataDevice: dataDevice, protected: protected)

        let entries: [Entry]
        switch list(rootPath) {
        case .success(let listing):
            entries = listing.entries
            lock.withLock { pending.unreadableCount += listing.unreadable }
        case .failure(let code): return .failed(.cannotScan(rootPath, errno: code.rawValue))
        }

        var topLevel: [FileNode] = []
        var folders: [(index: Int, copy: FileNode, path: String)] = []
        for entry in entries {
            let node = makeNode(entry)
            if entry.kind == .directory {
                let path = Self.join(rootPath, entry.name)
                switch rules.descent(path: path, device: entry.device) {
                case .enter: folders.append((topLevel.count, FileNode(name: entry.name, isDirectory: true, size: 0), path))
                case .deferred: leaveClosed(node)
                case .skip: break
                }
            }
            topLevel.append(node)
        }
        lock.withLock {
            pending.topLevel = topLevel
            pending.scannedCount += entries.count
            pending.currentPath = rootPath
        }

        DispatchQueue.concurrentPerform(iterations: folders.count) { i in
            let folder = folders[i]
            walk(folder.copy, path: folder.path, top: folder.index)
            if isCancelled { return }
            lock.withLock {
                pending.finished.append((folder.index, folder.copy))
                progress[folder.index] = nil
            }
        }
        return .done
    }

    /// Fills `node` with everything under `path`, using more threads for folders with several subfolders.
    private func walk(_ node: FileNode, path: String, top: Int) {
        if isCancelled { return }
        let entries: [Entry]
        let unreadable: Int
        switch list(path) {
        case .success(let listing):
            entries = listing.entries
            unreadable = listing.unreadable
        case .failure:
            node.mark(.unreadable)
            node.finish()
            lock.withLock { pending.unreadableCount += 1 }
            return
        }

        var children: [FileNode] = []
        children.reserveCapacity(entries.count)
        var subfolders: [(node: FileNode, path: String)] = []
        var bytes: Int64 = 0, files = 0
        for entry in entries {
            let child = makeNode(entry)
            children.append(child)
            if entry.kind == .directory {
                let childPath = Self.join(path, entry.name)
                switch rules.descent(path: childPath, device: entry.device) {
                case .enter: subfolders.append((child, childPath))
                case .deferred: leaveClosed(child)
                case .skip: break
                }
            } else {
                bytes += child.size
                files += 1
            }
        }
        node.setChildren(children)
        lock.withLock {
            let sofar = progress[top] ?? (0, 0)
            progress[top] = (sofar.size + bytes, sofar.files + files)
            pending.scannedCount += entries.count
            pending.unreadableCount += unreadable
            pending.currentPath = path
        }

        if subfolders.count > 1 {
            DispatchQueue.concurrentPerform(iterations: subfolders.count) { i in
                walk(subfolders[i].node, path: subfolders[i].path, top: top)
            }
        } else if let only = subfolders.first {
            walk(only.node, path: only.path, top: top)
        }
        node.finish()
    }

    /// A protected folder: named in the tree from its parent's listing, never opened.
    private func leaveClosed(_ node: FileNode) {
        node.mark(.notScanned)
        node.finish()
        lock.withLock { pending.notScannedCount += 1 }
    }

    /// Lists one folder, first noting it when tracing.
    private func list(_ path: String) -> Result<Listing, ReadError> {
        if traceOpens {
            lock.withLock { opened.append(path) }
            FileHandle.standardError.write(Data("Slice opens \(path)\n".utf8))
        }
        return Self.readFolder(path, isCancelled: { self.isCancelled })
    }

    private func makeNode(_ entry: Entry) -> FileNode {
        if entry.kind == .directory { return FileNode(name: entry.name, isDirectory: true, size: 0) }
        var size = entry.allocatedSize
        if entry.linkCount > 1 {
            let first = linkLock.withLock { seenLinks.insert(HardLinkKey(device: entry.device, inode: entry.inode)).inserted }
            if !first { size = 0 }
        }
        return FileNode(name: entry.name, isDirectory: false, size: size)
    }

    private static func join(_ base: String, _ name: String) -> String {
        base.hasSuffix("/") ? base + name : base + "/" + name
    }

    // MARK: Reading a folder

    struct Entry {
        enum Kind { case directory, symlink, other }
        let name: String
        let kind: Kind
        let device: Int32
        let inode: UInt64
        let linkCount: UInt32
        let allocatedSize: Int64
    }

    struct ReadError: Error { let rawValue: Int32 }

    /// One folder's entries, plus how many entries could not be read and were left out.
    struct Listing {
        var entries: [Entry] = []
        var unreadable = 0
    }

    /// Lists one folder with getattrlistbulk: one system call returns many entries with their sizes.
    /// Symlinks are never followed (O_NOFOLLOW, and their own size is what gets reported).
    static func readFolder(_ path: String, isCancelled: () -> Bool) -> Result<Listing, ReadError> {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return .failure(ReadError(rawValue: errno)) }
        defer { close(fd) }

        let returnedBit = attrgroup_t(truncatingIfNeeded: ATTR_CMN_RETURNED_ATTRS)
        let errorBit = attrgroup_t(truncatingIfNeeded: ATTR_CMN_ERROR)
        let nameBit = attrgroup_t(truncatingIfNeeded: ATTR_CMN_NAME)
        let devBit = attrgroup_t(truncatingIfNeeded: ATTR_CMN_DEVID)
        let typeBit = attrgroup_t(truncatingIfNeeded: ATTR_CMN_OBJTYPE)
        let idBit = attrgroup_t(truncatingIfNeeded: ATTR_CMN_FILEID)
        let linkBit = attrgroup_t(truncatingIfNeeded: ATTR_FILE_LINKCOUNT)
        let allocBit = attrgroup_t(truncatingIfNeeded: ATTR_FILE_ALLOCSIZE)

        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = returnedBit | errorBit | nameBit | devBit | typeBit | idBit
        request.fileattr = linkBit | allocBit

        let bufferSize = 64 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)
        defer { buffer.deallocate() }

        var listing = Listing()
        while true {
            if isCancelled() { return .success(listing) }
            let count = getattrlistbulk(fd, &request, buffer, bufferSize, 0)
            if count < 0 { return .failure(ReadError(rawValue: errno)) }
            if count == 0 { return .success(listing) }

            var start = buffer
            for _ in 0..<count {
                let length = Int(start.loadUnaligned(as: UInt32.self))
                defer { start += length }
                var field = start + MemoryLayout<UInt32>.size
                let returned = field.loadUnaligned(as: attribute_set_t.self)
                field += MemoryLayout<attribute_set_t>.size

                // Fields come in bit order, except the error, which comes first. Each is present only if returned.
                var failed: UInt32 = 0
                if returned.commonattr & errorBit != 0 {
                    failed = field.loadUnaligned(as: UInt32.self)
                    field += MemoryLayout<UInt32>.size
                }
                var name = ""
                if returned.commonattr & nameBit != 0 {
                    let ref = field.loadUnaligned(as: attrreference_t.self)
                    name = String(cString: (field + Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
                    field += MemoryLayout<attrreference_t>.size
                }
                if failed != 0 || name.isEmpty {
                    listing.unreadable += 1
                    continue
                }
                var device: Int32 = 0
                if returned.commonattr & devBit != 0 {
                    device = field.loadUnaligned(as: Int32.self)
                    field += MemoryLayout<Int32>.size
                }
                var type: UInt32 = 0
                if returned.commonattr & typeBit != 0 {
                    type = field.loadUnaligned(as: UInt32.self)
                    field += MemoryLayout<UInt32>.size
                }
                var inode: UInt64 = 0
                if returned.commonattr & idBit != 0 {
                    inode = field.loadUnaligned(as: UInt64.self)
                    field += MemoryLayout<UInt64>.size
                }
                var links: UInt32 = 1
                if returned.fileattr & linkBit != 0 {
                    links = field.loadUnaligned(as: UInt32.self)
                    field += MemoryLayout<UInt32>.size
                }
                var allocated: Int64 = 0
                if returned.fileattr & allocBit != 0 {
                    allocated = field.loadUnaligned(as: Int64.self)
                    field += MemoryLayout<Int64>.size
                }

                let kind: Entry.Kind = switch type {
                case UInt32(VDIR.rawValue): .directory
                case UInt32(VLNK.rawValue): .symlink
                default: .other
                }
                listing.entries.append(Entry(name: name, kind: kind, device: device, inode: inode,
                                             linkCount: links, allocatedSize: allocated))
            }
        }
    }
}
