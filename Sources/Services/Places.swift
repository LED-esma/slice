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

    /// The volumes mounted now, read from each mount point's volume values. Nothing inside a volume is opened.
    static func mountedVolumes() -> [VolumeFacts] {
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsRootFileSystemKey, .volumeIsLocalKey,
                                      .volumeIsInternalKey, .volumeTotalCapacityKey,
                                      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            let free = values.volumeAvailableCapacityForImportantUsage ?? values.volumeAvailableCapacity.map(Int64.init)
            return VolumeFacts(url: url, name: values.volumeLocalizedName ?? url.lastPathComponent,
                               isRoot: values.volumeIsRootFileSystem ?? false, isLocal: values.volumeIsLocal ?? false,
                               isInternal: values.volumeIsInternal ?? false,
                               total: values.volumeTotalCapacity.map(Int64.init), free: free)
        }
    }
}
