import Foundation

/// A place the start screen offers to scan: the startup disk, the home folder or another volume.
struct Place: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case startupDisk, homeFolder, volume }

    let name: String
    let url: URL
    let kind: Kind
    /// Size and free space in bytes, for disks. Nil for the home folder.
    let total: Int64?
    let free: Int64?

    var id: URL { url }
}

/// What Slice learns about one mounted volume, from its mount point only.
struct VolumeFacts: Sendable {
    let url: URL
    let name: String
    let isRoot: Bool
    let isLocal: Bool
    let isInternal: Bool
    let total: Int64?
    let free: Int64?
}

enum Places {
    /// The startup disk first, then the home folder, then other local volumes by name.
    /// Network volumes are left out: they are slow to scan and not what a disk usage start screen is for.
    static func list(volumes: [VolumeFacts], home: URL) -> [Place] {
        var places: [Place] = []
        if let disk = volumes.first(where: \.isRoot) {
            places.append(Place(name: disk.name, url: disk.url, kind: .startupDisk, total: disk.total, free: disk.free))
        }
        places.append(Place(name: home.lastPathComponent, url: home, kind: .homeFolder, total: nil, free: nil))
        let others = volumes.filter { !$0.isRoot && $0.isLocal }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        places += others.map { Place(name: $0.name, url: $0.url, kind: .volume, total: $0.total, free: $0.free) }
        return places
    }

    /// Mount points of external and network volumes, which macOS guards with a privacy dialog.
    static func guardedVolumePaths(_ volumes: [VolumeFacts]) -> [String] {
        volumes.filter { !$0.isRoot && (!$0.isLocal || !$0.isInternal) }.map(\.url.path)
    }

    /// The volumes mounted now. Nothing inside a volume is opened.
    /// The mount table is read without waiting on any file system (MNT_NOWAIT), so a stalled network mount
    /// can't freeze the window. Network volumes get no further calls; only local ones are asked for their
    /// name, whether they are internal, and (with `readingCapacity`) their size and free space.
    static func mountedVolumes(readingCapacity: Bool = true) -> [VolumeFacts] {
        var table: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&table, MNT_NOWAIT)
        guard count > 0, let table else { return [] }
        defer { free(table) }
        return (0..<Int(count)).compactMap { i in
            var mount = table[i]
            // Hidden system volumes, the same ones FileManager's skipHiddenVolumes leaves out.
            if mount.f_flags & UInt32(MNT_DONTBROWSE) != 0 { return nil }
            let path = withUnsafeBytes(of: &mount.f_mntonname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            let url = URL(fileURLWithPath: path, isDirectory: true)
            guard mount.f_flags & UInt32(MNT_LOCAL) != 0 else {
                return VolumeFacts(url: url, name: url.lastPathComponent, isRoot: false, isLocal: false,
                                   isInternal: false, total: nil, free: nil)
            }
            var keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeIsInternalKey]
            if readingCapacity {
                keys.formUnion([.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
            }
            let values = try? url.resourceValues(forKeys: keys)
            let free = values?.volumeAvailableCapacityForImportantUsage ?? values?.volumeAvailableCapacity.map(Int64.init)
            return VolumeFacts(url: url, name: values?.volumeLocalizedName ?? url.lastPathComponent,
                               isRoot: mount.f_flags & UInt32(MNT_ROOTFS) != 0, isLocal: true,
                               isInternal: values?.volumeIsInternal ?? false,
                               total: values?.volumeTotalCapacity.map(Int64.init), free: free)
        }
    }
}
