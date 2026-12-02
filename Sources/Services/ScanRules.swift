import Foundation

/// The scanner's decisions, kept free of file system calls so they can be tested directly.
struct ScanRules: Sendable {
    /// Devices (volumes) the scan may walk into.
    let devices: Set<Int32>
    /// Folders never walked into, as full paths.
    let skipped: Set<String>
    /// Protected folders left closed and marked "not scanned".
    var deferred = ProtectedFolders.none

    enum Descent { case enter, skip, deferred }

    /// Rules for a scan rooted at `rootPath` on device `rootDevice`.
    /// For "/" the Data volume is allowed too (its folders appear under / through firmlinks), but its
    /// mount point /System/Volumes/Data is skipped so it is not counted twice, and /Volumes is skipped.
    /// Protected folders below the root are deferred, unless the root is one of them or inside one:
    /// picking it is the user's consent.
    static func forRoot(_ rootPath: String, rootDevice: Int32, dataDevice: Int32?,
                        protected: ProtectedFolders = .none) -> ScanRules {
        var rules = ScanRules(devices: [rootDevice], skipped: [])
        if rootPath == "/" {
            var devices: Set<Int32> = [rootDevice]
            if let dataDevice { devices.insert(dataDevice) }
            rules = ScanRules(devices: devices, skipped: ["/System/Volumes/Data", "/Volumes"])
        }
        if !protected.encloses(rootPath) { rules.deferred = protected }
        return rules
    }

    /// The one gate. What to do with the folder at `path` on `device`, known from its parent's listing alone.
    func descent(path: String, device: Int32) -> Descent {
        if deferred.contains(path) { return .deferred }
        return devices.contains(device) && !skipped.contains(path) ? .enter : .skip
    }

    /// Whether to walk into the folder at `path` that lives on `device`.
    func shouldDescend(path: String, device: Int32) -> Bool {
        descent(path: path, device: device) == .enter
    }
}

/// Folders where macOS may show a privacy dialog the moment an app opens them.
/// The scanner never opens them unless the user picked them or asked for them.
///
/// Paths are compared ignoring case, as the startup disk does, so /users/ME/desktop still matches.
/// Limit: on a case-sensitive disk, a folder whose name differs from a protected one only in case is also
/// left closed. It can still be scanned on request.
struct ProtectedFolders: Sendable, Equatable {
    /// Exact folders in the home folder, stored in lowercase.
    let folders: Set<String>
    /// Mount points of external and network volumes, stored in lowercase.
    let volumes: Set<String>
    /// Folders in which any `*.photoslibrary` package, at any depth, is protected. Stored in lowercase.
    let photoFolders: Set<String>
    /// Folders the user has already scanned on request. They are no longer deferred.
    var allowed: Set<String> = [] { didSet { allowedKeys = Set(allowed.map(Self.key)) } }
    private var allowedKeys: Set<String> = []

    init(folders: Set<String>, volumes: Set<String> = [], photoFolders: Set<String>) {
        self.folders = Set(folders.map(Self.key))
        self.volumes = Set(volumes.map(Self.key))
        self.photoFolders = Set(photoFolders.map(Self.key))
    }

    static let none = ProtectedFolders(folders: [], photoFolders: [])

    /// The list for the user whose home folder is `home` (already resolved), plus the mount points of
    /// external and network volumes. Built from names only: nothing here touches the folders.
    /// Left out: ~/Music/Music/Media.localized, because it could not be confirmed to be protected.
    static func standard(home: String, volumes: [String]) -> ProtectedFolders {
        let inHome = ["Desktop", "Documents", "Downloads",
                      "Library/Mobile Documents", "Library/CloudStorage", "Library/Containers",
                      "Library/Group Containers", "Library/Mail", "Library/Messages", "Library/Safari"]
        return ProtectedFolders(folders: Set(inHome.map { normalized(home + "/" + $0) }),
                                volumes: Set(volumes.map(normalized)),
                                photoFolders: [normalized(home + "/Pictures")])
    }

    /// Whether `path` is itself a protected folder that has not been allowed.
    func contains(_ path: String) -> Bool {
        if folders.isEmpty && volumes.isEmpty && photoFolders.isEmpty { return false }
        let path = Self.key(path)
        guard !allowedKeys.contains(path) else { return false }
        if folders.contains(path) || volumes.contains(path) { return true }
        return path.hasSuffix(".photoslibrary") && photoFolders.contains { Self.isInside(path, $0) }
    }

    /// Whether `path` is a protected folder or lies inside one.
    func encloses(_ path: String) -> Bool {
        let path = Self.key(path)
        if folders.union(volumes).contains(where: { path == $0 || Self.isInside(path, $0) }) { return true }
        // A photo library anywhere along the path counts too.
        var parts = (path as NSString).pathComponents
        while parts.count > 1 {
            let candidate = NSString.path(withComponents: parts)
            if candidate.hasSuffix(".photoslibrary"), photoFolders.contains(where: { Self.isInside(candidate, $0) }) {
                return true
            }
            parts.removeLast()
        }
        return false
    }

    /// Whether a scan of `root` could reach a protected folder.
    func mayDefer(below root: String) -> Bool {
        let root = Self.key(root)
        return folders.union(volumes).contains { Self.isInside($0, root) }
            || photoFolders.contains { $0 == root || Self.isInside($0, root) || Self.isInside(root, $0) }
    }

    /// Whether consent for `path` may be saved. A volume's mount point may not: another disk can be
    /// mounted at the same place later.
    func canRemember(_ path: String) -> Bool {
        !volumes.contains(Self.key(path))
    }

    /// Whether `path` is strictly inside `folder`, comparing whole names (Documents2 is not inside Documents).
    static func isInside(_ path: String, _ folder: String) -> Bool {
        let p = (key(path) as NSString).pathComponents, f = (key(folder) as NSString).pathComponents
        return p.count > f.count && Array(p.prefix(f.count)) == f
    }

    /// The form paths are compared in.
    private static func key(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func normalized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardized.path
    }
}

/// Folders the user has scanned on request, saved so Slice never asks about them twice.
enum AllowedFolders {
    static let key = "AllowedFolders"

    /// The saved list, keeping only full paths. The value comes from outside the app, so anything else is dropped.
    static func read(_ value: Any?) -> Set<String> {
        guard let list = value as? [Any] else { return [] }
        return Set(list.compactMap { item in (item as? String).flatMap { $0.hasPrefix("/") ? $0 : nil } })
    }

    /// Why `node` can't be scanned on request right now, or nil when it can.
    static func refusal(for node: FileNode, root: FileNode?, scanning: Bool) -> SliceError? {
        if scanning { return SliceError(message: "Slice is still scanning. Try again when it finishes.") }
        guard let root, node.topmost === root, node !== root, node.isDirectory else {
            return SliceError(message: "\(node.name) is no longer in this scan.")
        }
        return nil
    }
}

/// What Slice does when it starts.
enum LaunchRules {
    /// The folder after `--scan`, if any. Without it, nothing is scanned at launch.
    /// (A folder opened on the app arrives separately, through the app delegate.)
    static func scanPath(in arguments: [String]) -> String? {
        guard let i = arguments.firstIndex(of: "--scan"), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    /// Whether to print every folder the scanner opens, to check which folders a scan touches.
    static func traceOpens(arguments: [String], environment: [String: String]) -> Bool {
        arguments.contains("--trace-opens") || environment["SLICE_TRACE_OPENS"] == "1"
    }
}

/// Remembers hard-linked files so each one is counted once per scan.
struct HardLinkKey: Hashable, Sendable {
    let device: Int32
    let inode: UInt64
}

/// Plain-English reasons for things the model refuses or fails to do.
struct SliceError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }

    static func cannotScan(_ path: String, errno code: Int32) -> SliceError {
        switch code {
        case ENOENT, ENOTDIR: SliceError(message: "This folder does not exist: \(path)")
        default: SliceError(message: "Slice can't read this folder: \(path)")
        }
    }

    /// For a scan root that is a file. Names only the file, so a long path does not wrap.
    static func notAFolder(_ path: String) -> SliceError {
        SliceError(message: "Slice measures folders. \"\(URL(fileURLWithPath: path).lastPathComponent)\" is a file.")
    }
}

enum TrashRules {
    /// Why `node` may not go to the Trash right now, or nil when it may.
    /// `pending` holds top-level folders whose scan has not finished.
    static func refusal(for node: FileNode, root: FileNode?, pending: Set<ObjectIdentifier>) -> SliceError? {
        guard let root, node.topmost === root else {
            return SliceError(message: "\(node.name) is no longer in this scan.")
        }
        if node === root { return SliceError(message: "Slice can't move the folder it is showing to the Trash.") }
        // Its size shows as zero only because it was never opened.
        if node.status == .notScanned {
            return SliceError(message: "\(node.name) has not been measured yet. Scan it first.")
        }
        if pending.contains(ObjectIdentifier(node)) {
            return SliceError(message: "\(node.name) is still being measured. Try again when it finishes.")
        }
        return nil
    }

    enum DiskKind { case folder, notFolder }

    /// Why `node` may not go to the Trash given what is at its path now (nil means nothing is), or nil when it may.
    static func diskRefusal(for node: FileNode, onDisk: DiskKind?) -> SliceError? {
        guard let onDisk else { return SliceError(message: "\(node.name) is no longer there. Scan again to update.") }
        if (onDisk == .folder) != node.isDirectory {
            return SliceError(message: "\(node.name) has changed since the scan. Scan again to update.")
        }
        return nil
    }

    /// The folder in the tree under `root` where an item put back at `path` belongs, found by walking
    /// the path's folder names down from the root. Nil when the tree does not show that folder, when that
    /// folder is still being measured (the scan would overwrite it), or when it already lists an item of that name.
    static func putBackFolder(for path: String, root: FileNode?, pending: Set<ObjectIdentifier>, scanning: Bool) -> FileNode? {
        guard let root else { return nil }
        let parts = (path as NSString).pathComponents
        let rootParts = (root.path as NSString).pathComponents
        guard parts.count > rootParts.count, Array(parts.prefix(rootParts.count)) == rootParts else { return nil }
        var folder = root
        for name in parts[rootParts.count ..< parts.count - 1] {
            guard let next = folder.children.first(where: { $0.isDirectory && $0.name == name }),
                  !pending.contains(ObjectIdentifier(next)) else { return nil }
            folder = next
        }
        // While a scan runs, the root's own list of items is replaced when the scanner reports it.
        if folder === root && scanning { return nil }
        guard let name = parts.last, !folder.children.contains(where: { $0.name == name }) else { return nil }
        return folder
    }
}
