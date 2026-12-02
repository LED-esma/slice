import XCTest

/// Scans a temp folder laid out like a home folder. The real protected folders are never touched:
/// the protected list, the saved settings and the Full Disk Access answer are all the test's own.
@MainActor final class DeferredScanTests: XCTestCase {
    private var home: String!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var protected: ProtectedFolders!
    private var sizes: [String: Int64] = [:]

    /// The protected folders in the fixture, relative to its home.
    private let deferredNames = ["Desktop", "Documents", "Downloads", "Library/Containers",
                                 "Pictures/Photos Library.photoslibrary"]

    override func setUp() async throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("SliceDeferred-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        home = base.resolvingSymlinksInPath().path
        suiteName = "SliceTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        protected = .standard(home: home, volumes: [])
        sizes = [:]
        for (path, bytes) in [("Desktop/a.bin", 30_000), ("Documents/b.bin", 9_000), ("Documents/Projects/p.bin", 2_000),
                              ("Documents2/c.bin", 7_000), ("Downloads/d.bin", 5_000),
                              ("Library/Containers/app/e.bin", 4_000), ("Library/Preferences/f.bin", 3_000),
                              ("Pictures/Photos Library.photoslibrary/g.bin", 6_000), ("Pictures/trip/h.bin", 1_000)] {
            sizes[path] = try write(path, bytes: bytes)
        }
    }

    override func tearDown() async throws {
        for item in (try? FileManager.default.subpathsOfDirectory(atPath: home)) ?? [] {
            chmod(home + "/" + item, 0o755)
        }
        try? FileManager.default.removeItem(atPath: home)
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: Helpers

    @discardableResult
    private func write(_ path: String, bytes: Int) throws -> Int64 {
        let url = URL(fileURLWithPath: home + "/" + path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, bytes) }
        try data.write(to: url)
        var info = stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        return Int64(info.st_blocks) * 512
    }

    private func model(fullDiskAccess: Bool = false, probes: ProbeCount? = nil) -> ScanModel {
        ScanModel(protected: protected, defaults: defaults, fullDiskAccessProbe: {
            probes?.count += 1
            return fullDiskAccess
        })
    }

    private final class ProbeCount { var count = 0 }

    private func scan(_ model: ScanModel, _ path: String) async throws {
        model.scan(URL(fileURLWithPath: path))
        let deadline = Date().addingTimeInterval(20)
        while model.state == .scanning && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.state, .done)
    }

    private func waitForRequest(_ model: ScanModel, _ node: FileNode) async throws {
        let deadline = Date().addingTimeInterval(20)
        while model.isMeasuring(node) && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.isMeasuring(node), "scan on request did not finish")
    }

    private func node(_ path: String, in root: FileNode) -> FileNode? {
        var node: FileNode? = root
        for part in path.split(separator: "/") { node = node?.children.first { $0.name == part } }
        return node
    }

    private func allNodes(_ node: FileNode) -> [FileNode] {
        [node] + node.children.flatMap(allNodes)
    }

    private func total(except skipped: [String]) -> Int64 {
        sizes.filter { entry in !skipped.contains { entry.key.hasPrefix($0 + "/") } }.values.reduce(0, +)
    }

    // MARK: A home-like scan

    func testScanOpensNothingInsideAProtectedFolder() async throws {
        let job = ScanJob(rootPath: home, protected: protected, traceOpens: true)
        job.run()
        XCTAssertEqual(job.take().outcome, .done)
        let opened = job.openedPaths
        let inside = opened.filter { protected.encloses($0) }
        XCTAssertEqual(inside, [], "opened a protected folder")
        XCTAssertTrue(opened.contains(home + "/Documents2"), "the scan did run: \(opened)")
        XCTAssertTrue(opened.contains(home + "/Pictures/trip"))
        XCTAssertTrue(opened.contains(home + "/Library/Preferences"))
    }

    func testTheScannerMatchesProtectedFoldersInAnyCase() async throws {
        try XCTSkipIf(pathconf(home, _PC_CASE_SENSITIVE) == 1, "this disk is case-sensitive")
        let job = ScanJob(rootPath: home.uppercased(), protected: protected, traceOpens: true)
        job.run()
        XCTAssertEqual(job.take().outcome, .done)
        XCTAssertEqual(job.openedPaths.filter { protected.encloses($0) }, [], "opened a protected folder")
        XCTAssertTrue(job.openedPaths.contains(home.uppercased() + "/Documents2"), "the scan did run")
    }

    func testARootTypedInAnotherCaseIsSpelledAsOnDisk() async throws {
        try XCTSkipIf(pathconf(home, _PC_CASE_SENSITIVE) == 1, "this disk is case-sensitive")
        let model = model()
        try await scan(model, home.uppercased())
        let root = try XCTUnwrap(model.root)
        XCTAssertEqual(root.path, home)
        XCTAssertEqual(model.notScannedCount, deferredNames.count)
        XCTAssertEqual(node("Desktop", in: root)?.status, .notScanned)
    }

    func testConsentForAVolumeLastsForThisSessionOnly() async throws {
        let volume = home + "/Volume"
        let size = try write("Volume/v.bin", bytes: 8_000)
        protected = .standard(home: home, volumes: [volume])

        let first = model()
        try await scan(first, home)
        let mount = try XCTUnwrap(node("Volume", in: try XCTUnwrap(first.root)))
        XCTAssertEqual(mount.status, .notScanned)
        try first.scanDeferred(mount)
        try await waitForRequest(first, mount)
        XCTAssertEqual(mount.size, size)
        XCTAssertNil(defaults.object(forKey: AllowedFolders.key), "a volume's mount point is never saved")

        try await scan(first, home)
        XCTAssertEqual(node("Volume", in: first.root!)?.status, .scanned, "still allowed in this session")

        // A later launch asks again, even if an earlier build saved the path.
        defaults.set([volume], forKey: AllowedFolders.key)
        let later = model()
        try await scan(later, home)
        XCTAssertEqual(node("Volume", in: later.root!)?.status, .notScanned)
    }

    func testProtectedFoldersShowOnceAsNotScanned() async throws {
        let probes = ProbeCount()
        let model = model(probes: probes)
        try await scan(model, home)
        let root = try XCTUnwrap(model.root)

        for name in deferredNames {
            let folder = try XCTUnwrap(node(name, in: root), name)
            XCTAssertEqual(folder.status, .notScanned, name)
            XCTAssertEqual(folder.size, 0, name)
            XCTAssertEqual(folder.children.count, 0, name)
            XCTAssertEqual(allNodes(root).filter { $0.path == folder.path }.count, 1, name)
        }
        XCTAssertEqual(model.notScannedCount, deferredNames.count)
        XCTAssertEqual(node("Documents2", in: root)?.status, .scanned)
        XCTAssertEqual(node("Documents2", in: root)?.size, sizes["Documents2/c.bin"])
        XCTAssertEqual(root.size, total(except: deferredNames))
        XCTAssertEqual(model.unreadableCount, 0)
        XCTAssertEqual(probes.count, 1, "Full Disk Access is checked once when the scan starts")
        XCTAssertThrowsError(try model.trash(try XCTUnwrap(node("Desktop", in: root))), "a folder shown as empty only because it was never opened")
    }

    func testAPickedProtectedFolderIsScannedFully() async throws {
        for picked in ["Documents", "Documents/Projects", "Pictures/Photos Library.photoslibrary"] {
            let probes = ProbeCount()
            let model = model(probes: probes)
            try await scan(model, home + "/" + picked)
            let root = try XCTUnwrap(model.root)
            XCTAssertEqual(model.notScannedCount, 0, picked)
            XCTAssertTrue(allNodes(root).allSatisfy { $0.status == .scanned }, picked)
            XCTAssertEqual(root.size, sizes.filter { $0.key.hasPrefix(picked + "/") }.values.reduce(0, +), picked)
            XCTAssertEqual(probes.count, 0, "no reason to probe for \(picked)")
        }
    }

    func testFullDiskAccessMeansNothingIsLeftClosed() async throws {
        let model = model(fullDiskAccess: true)
        try await scan(model, home)
        XCTAssertTrue(model.hasFullDiskAccess)
        XCTAssertEqual(model.notScannedCount, 0)
        XCTAssertEqual(model.root?.size, total(except: []))
        XCTAssertEqual(node("Desktop", in: model.root!)?.status, .scanned)
    }

    // MARK: Scan on request

    func testScanOnRequestFillsTheFolderAndIsRemembered() async throws {
        let model = model()
        try await scan(model, home)
        let root = try XCTUnwrap(model.root)
        let desktop = try XCTUnwrap(node("Desktop", in: root))
        let before = root.size, revision = model.revision, scanned = model.scannedCount

        try model.scanDeferred(desktop)
        XCTAssertTrue(model.isMeasuring(desktop))
        XCTAssertThrowsError(try model.trash(desktop), "not while it is measured")
        try await waitForRequest(model, desktop)

        let a = try XCTUnwrap(sizes["Desktop/a.bin"])
        XCTAssertEqual(desktop.status, .scanned)
        XCTAssertEqual(desktop.size, a)
        XCTAssertEqual(desktop.children.map(\.name), ["a.bin"])
        XCTAssertEqual(root.size, before + a)
        XCTAssertEqual(root.fileCount, allNodes(root).filter { !$0.isDirectory }.count)
        XCTAssertEqual(root.children.map(\.size), root.children.map(\.size).sorted(by: >), "still biggest first")
        XCTAssertGreaterThan(model.revision, revision)
        XCTAssertGreaterThan(model.scannedCount, scanned)
        XCTAssertEqual(model.notScannedCount, deferredNames.count - 1)
        XCTAssertEqual(AllowedFolders.read(defaults.object(forKey: AllowedFolders.key)), [home + "/Desktop"])

        // The next scan enters it without being asked.
        try await scan(model, home)
        let again = try XCTUnwrap(node("Desktop", in: try XCTUnwrap(model.root)))
        XCTAssertEqual(again.status, .scanned)
        XCTAssertEqual(again.size, a)
        XCTAssertEqual(model.notScannedCount, deferredNames.count - 1)
    }

    func testScanOnRequestThatCannotReadMarksTheFolderUnreadable() async throws {
        XCTAssertEqual(chmod(home + "/Documents", 0), 0)
        let model = model()
        try await scan(model, home)
        let root = try XCTUnwrap(model.root)
        let documents = try XCTUnwrap(node("Documents", in: root))
        let before = root.size, revision = model.revision

        try model.scanDeferred(documents)
        try await waitForRequest(model, documents)
        XCTAssertEqual(documents.status, .unreadable)
        XCTAssertEqual(documents.size, 0)
        XCTAssertEqual(root.size, before)
        XCTAssertEqual(model.unreadableCount, 1)
        XCTAssertEqual(model.notScannedCount, deferredNames.count - 1)
        XCTAssertGreaterThan(model.revision, revision)
        XCTAssertNil(defaults.object(forKey: AllowedFolders.key), "a refused folder is not remembered")
    }

    func testScanOnRequestIsRefusedDuringAFullScan() async throws {
        let model = model()
        model.scan(URL(fileURLWithPath: "/System/Library"))
        let root = try XCTUnwrap(model.root)
        XCTAssertThrowsError(try model.scanDeferred(root)) { error in
            XCTAssertEqual((error as? SliceError)?.message, "Slice is still scanning. Try again when it finishes.")
        }
        model.cancel()
    }

    func testANewScanStopsAScanOnRequest() async throws {
        let model = model()
        try await scan(model, home)
        let desktop = try XCTUnwrap(node("Desktop", in: try XCTUnwrap(model.root)))
        try model.scanDeferred(desktop)
        model.scan(URL(fileURLWithPath: home))
        XCTAssertFalse(model.isMeasuring(desktop))
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(model.state, .done)
        XCTAssertEqual(desktop.status, .notScanned, "the old tree is left alone")
        XCTAssertEqual(desktop.size, 0)
        XCTAssertNil(defaults.object(forKey: AllowedFolders.key))
        XCTAssertEqual(node("Desktop", in: model.root!)?.status, .notScanned)
    }

    func testEveryFolderLeftClosedIsListedAtAnyDepthAndLeavesTheListOnceScanned() async throws {
        try write("Pictures/Old/Older.photoslibrary/i.bin", bytes: 2_000)
        let model = model()
        try await scan(model, home)
        let expected = ["Desktop", "Documents", "Downloads", "Library/Containers",
                        "Pictures/Old/Older.photoslibrary", "Pictures/Photos Library.photoslibrary"]
        XCTAssertEqual(model.notScannedFolders().map(\.path), expected.map { home + "/" + $0 }, "path order, every depth")
        XCTAssertEqual(model.notScannedFolders().count, model.notScannedCount, "the list and the count agree")
        XCTAssertEqual(model.notScannedFolders().map(\.path), model.notScannedFolders().map(\.path), "same order again")

        let root = try XCTUnwrap(model.root)
        let containers = try XCTUnwrap(node("Library/Containers", in: root))
        let before = root.size
        try model.scanDeferred(containers)
        XCTAssertTrue(model.notScannedFolders().contains { $0 === containers }, "still listed while it is scanned")
        try await waitForRequest(model, containers)
        XCTAssertEqual(model.notScannedFolders().map(\.path), expected.filter { $0 != "Library/Containers" }.map { home + "/" + $0 })
        XCTAssertEqual(model.notScannedFolders().count, model.notScannedCount)
        XCTAssertEqual(root.size, before + sizes["Library/Containers/app/e.bin"]!, "its size joins the total")
    }
}
