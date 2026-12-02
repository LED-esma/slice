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
}
