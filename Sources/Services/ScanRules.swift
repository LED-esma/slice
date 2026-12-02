import Foundation

/// The scanner's decisions, kept free of file system calls so they can be tested directly.
struct ScanRules: Sendable {
    /// Devices (volumes) the scan may walk into.
    let devices: Set<Int32>
    /// Folders never walked into, as full paths.
    let skipped: Set<String>

    /// Rules for a scan rooted at `rootPath` on device `rootDevice`.
    /// For "/" the Data volume is allowed too (its folders appear under / through firmlinks), but its
    /// mount point /System/Volumes/Data is skipped so it is not counted twice, and /Volumes is skipped.
    static func forRoot(_ rootPath: String, rootDevice: Int32, dataDevice: Int32?) -> ScanRules {
        guard rootPath == "/" else { return ScanRules(devices: [rootDevice], skipped: []) }
        var devices: Set<Int32> = [rootDevice]
        if let dataDevice { devices.insert(dataDevice) }
        return ScanRules(devices: devices, skipped: ["/System/Volumes/Data", "/Volumes"])
    }

    /// Whether to walk into the folder at `path` that lives on `device`.
    func shouldDescend(path: String, device: Int32) -> Bool {
        devices.contains(device) && !skipped.contains(path)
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
