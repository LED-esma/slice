import Foundation

/// The words the window uses for sizes, folders and places. Kept free of SwiftUI so tests can read them.
enum Wording {
    /// What a list row shows where its size would be.
    enum RowSize: Equatable {
        /// A measured size, or "Empty".
        case size(String)
        /// A running size while the scan is still counting this folder.
        case counting(String)
        /// A folder the scan left closed, being scanned now because the user asked.
        case scanning
        /// A folder the scan left closed. Its size is unknown.
        case notScanned
        /// A folder macOS would not let Slice open.
        case noAccess

        var text: String {
            switch self {
            case .size(let text), .counting(let text): text
            case .scanning: "Scanning"
            case .notScanned: "Not scanned"
            case .noAccess: "No access"
            }
        }
    }

    /// What a row shows for `node`. `measuring` is true while its size is still being counted.
    static func rowSize(of node: FileNode, measuring: Bool) -> RowSize {
        switch node.status {
        case .notScanned: measuring ? .scanning : .notScanned
        case .unreadable: measuring ? .scanning : .noAccess
        case .scanned: measuring ? .counting(formatBytes(node.size)) : .size(sizeText(node.size))
        }
    }

    /// Whether a dropped item is a folder Slice can scan: a local folder, not a file or a web address.
    static func canScanDropped(isFileURL: Bool, isDirectory: Bool?) -> Bool {
        isFileURL && isDirectory == true
    }

    /// The window title: the startup disk's name for a whole-disk scan (whose root is "/"), else the root's name.
    static func windowTitle(rootName: String?, places: [Place]) -> String {
        guard let rootName else { return "Slice" }
        guard rootName == "/" else { return rootName }
        return places.first { $0.kind == .startupDisk }?.name ?? rootName
    }

    /// How full a disk is: the used share for its bar, and the same in words.
    struct Capacity: Equatable {
        let used: Double
        let text: String
    }

    /// Nil when the disk did not say how big it is (the home folder, or a volume that reports nothing).
    static func capacity(total: Int64?, free: Int64?) -> Capacity? {
        guard let total, let free, total > 0 else { return nil }
        let left = min(max(free, 0), total)
        let used = total - left
        return Capacity(used: Double(used) / Double(total),
                        text: "\(formatBytes(used)) used, \(formatBytes(left)) free")
    }

    /// The scan's totals for the status line. For a whole disk, `used` is the disk's used space, and the line
    /// says how much of it the scan measured instead of counting files.
    static func totals(size: Int64, files: Int, isEmpty: Bool, used: Int64?) -> String {
        guard !isEmpty else { return "No items" }
        if let used { return "\(formatBytes(size)) measured of \(formatBytes(used)) used" }
        return "\(formatBytes(size)) in \(files == 1 ? "1 file" : "\(files.formatted()) files")"
    }

    /// The used space of the disk a scan covers whole (the startup disk or another volume), else nil.
    static func usedSpace(rootPath: String, places: [Place], total: Int64, free: Int64) -> Int64? {
        guard total > 0, places.contains(where: { $0.kind != .homeFolder && $0.url.path == rootPath }) else { return nil }
        return total - min(max(free, 0), total)
    }

    /// Where a folder sits, enough to tell two of the same name apart: its parent's path inside the scan,
    /// or the scan's own name for a folder at the top.
    static func location(of node: FileNode, rootTitle: String) -> String {
        guard let parent = node.parent, parent.parent != nil else { return rootTitle }
        var names: [String] = []
        var folder: FileNode? = parent
        while let f = folder, f.parent != nil {
            names.append(f.name)
            folder = f.parent
        }
        return names.reversed().joined(separator: "/")
    }

    static func notScanned(_ count: Int) -> String {
        count == 1 ? "1 folder not scanned" : "\(count.formatted()) folders not scanned"
    }

    static func unreadable(_ count: Int) -> String {
        count == 1 ? "1 folder could not be read" : "\(count.formatted()) folders could not be read"
    }

    /// The SF Symbol for a place on the start screen.
    static func symbol(for kind: Place.Kind) -> String {
        switch kind {
        case .startupDisk: "internaldrive"
        case .homeFolder: "house"
        case .volume: "externaldrive"
        }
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
