import Observation
import XCTest

/// Scans real folders the test builds in a temp folder. Only those files are ever trashed, and every trash is undone.
@MainActor final class ScanModelTests: XCTestCase {
    private var folder: URL!
    /// A big, read-only system folder that takes seconds to scan, for cancel tests.
    private let bigFolder = URL(fileURLWithPath: "/System/Library")

    override func setUp() async throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("SliceTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        // Give back permissions taken away by a test so the folder can be removed.
        for item in (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? [] {
            chmod(folder.appendingPathComponent(item).path, 0o755)
        }
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Helpers

    @discardableResult
    private func write(_ path: String, bytes: Int) throws -> Int64 {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, bytes) }
        try data.write(to: url)
        return allocated(url.path)
    }

    private func allocated(_ path: String) -> Int64 {
        var info = stat()
        XCTAssertEqual(lstat(path, &info), 0, path)
        return Int64(info.st_blocks) * 512
    }

    private func waitForScan(_ model: ScanModel, timeout: TimeInterval = 20) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while model.state == .scanning {
            XCTAssertLessThan(Date(), deadline, "scan did not finish")
            if Date() > deadline { return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func node(_ path: String, in root: FileNode) -> FileNode? {
        var node: FileNode? = root
        for part in path.split(separator: "/") { node = node?.children.first { $0.name == part } }
        return node
    }

    private func allNodes(_ node: FileNode) -> [FileNode] {
        [node] + node.children.flatMap(allNodes)
    }

    // MARK: Sizes

    func testTotalEqualsWhatTheFixtureHolds() async throws {
        var expected: Int64 = 0
        expected += try write("top.bin", bytes: 300_000)
        expected += try write("a/one.bin", bytes: 5_000)
        expected += try write("a/b/two.bin", bytes: 70_000)
        expected += try write("a/b/c/three.bin", bytes: 1)
        expected += try write("a/b/c/empty.bin", bytes: 0)
        expected += try write("d/four.bin", bytes: 9_000)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("emptyFolder"), withIntermediateDirectories: true)

        let model = ScanModel()
        model.scan(folder)
        XCTAssertNotNil(model.root, "root is set at once")
        try await waitForScan(model)

        XCTAssertEqual(model.state, .done)
        let root = try XCTUnwrap(model.root)
        XCTAssertEqual(root.size, expected)
        XCTAssertEqual(root.fileCount, 6)
        XCTAssertEqual(model.unreadableCount, 0)
        XCTAssertEqual(root.children.map(\.size), root.children.map(\.size).sorted(by: >), "biggest first")
        XCTAssertEqual(node("a/b", in: root)?.size, allocated(folder.path + "/a/b/two.bin") + allocated(folder.path + "/a/b/c/three.bin"))
        XCTAssertEqual(node("a/b/c/three.bin", in: root)?.url.path, folder.resolvingSymlinksInPath().path + "/a/b/c/three.bin")
    }

    func testHardLinkedFileCountsOnce() async throws {
        let size = try write("a/original.bin", bytes: 200_000)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("b"), withIntermediateDirectories: true)
        XCTAssertEqual(link(folder.path + "/a/original.bin", folder.path + "/b/link.bin"), 0)

        let model = ScanModel()
        model.scan(folder)
        try await waitForScan(model)
        XCTAssertEqual(model.root?.size, size)
    }

    func testSymlinkToBigFolderIsNotFollowed() async throws {
        let size = try write("small.bin", bytes: 4_000)
        let link = folder.appendingPathComponent("system")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: bigFolder)

        let model = ScanModel()
        model.scan(folder)
        try await waitForScan(model)
        XCTAssertEqual(model.state, .done)
        XCTAssertEqual(model.root?.size, size + allocated(link.path))
        XCTAssertEqual(model.root?.fileCount, 2)
        XCTAssertEqual(node("system", in: model.root!)?.isDirectory, false)
    }

    func testUnreadableFolderIsSkippedAndCounted() async throws {
        let size = try write("open/readable.bin", bytes: 10_000)
        try write("locked/hidden.bin", bytes: 500_000)
        XCTAssertEqual(chmod(folder.path + "/locked", 0), 0)

        let model = ScanModel()
        model.scan(folder)
        try await waitForScan(model)
        XCTAssertEqual(model.state, .done)
        XCTAssertEqual(model.unreadableCount, 1)
        XCTAssertEqual(model.root?.size, size)
        let locked = try XCTUnwrap(node("locked", in: try XCTUnwrap(model.root)))
        XCTAssertEqual(locked.status, .unreadable)
        XCTAssertEqual(locked.size, 0)
        XCTAssertEqual(locked.fileCount, 0)
        XCTAssertEqual(node("open", in: model.root!)?.status, .scanned)
    }

    func testMissingRootFails() async throws {
        let model = ScanModel()
        model.scan(folder.appendingPathComponent("does-not-exist"))
        try await waitForScan(model)
        guard case .failed(let message) = model.state else { return XCTFail("state is \(model.state)") }
        XCTAssertTrue(message.hasPrefix("This folder does not exist"), message)
        XCTAssertNil(model.root)
    }

    // MARK: Cancel and restart

    func testCancelStopsTheEngineQuickly() async throws {
        let job = ScanJob(rootPath: bigFolder.path)
        DispatchQueue.global().async { job.run() }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(job.hasStopped, "the folder must still be scanning for this test to mean anything")
        job.cancel()
        let asked = Date()
        while !job.hasStopped && Date().timeIntervalSince(asked) < 2 { try await Task.sleep(for: .milliseconds(5)) }
        let took = Date().timeIntervalSince(asked)
        XCTAssertLessThan(took, 0.25, "cancel took \(took) s")
        XCTAssertEqual(job.take().outcome, .cancelled)
    }

    func testCancelLeavesModelIdleAndStill() async throws {
        let model = ScanModel()
        model.scan(bigFolder)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(model.state, .scanning)
        model.cancel()
        XCTAssertEqual(model.state, .idle)
        let revision = model.revision
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(model.revision, revision, "nothing changes after cancel")
    }

    func testSecondScanShowsOnlyTheSecondFolder() async throws {
        let size = try write("x/mine.bin", bytes: 50_000)
        let model = ScanModel()
        model.scan(bigFolder)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(model.state, .scanning)
        model.scan(folder)
        try await waitForScan(model)

        let root = try XCTUnwrap(model.root)
        let prefix = folder.resolvingSymlinksInPath().path
        XCTAssertEqual(root.path, prefix)
        XCTAssertEqual(root.size, size)
        XCTAssertTrue(allNodes(root).allSatisfy { $0.path.hasPrefix(prefix) })

        let revision = model.revision
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(model.revision, revision, "the old scan must not touch the new tree")
        XCTAssertEqual(root.size, size)
        XCTAssertEqual(root.children.map(\.name), ["x"])
    }

    // MARK: Trash

    func testTrashShrinksTreeAndUndoPutsItBack() async throws {
        let bigSize = try write("sub/big.bin", bytes: 300_000)
        let smallSize = try write("sub/small.bin", bytes: 5_000)
        let otherSize = try write("other.bin", bytes: 20_000)
        let model = ScanModel()
        addTeardownBlock { @MainActor in Self.cleanUp(model) }
        model.scan(folder)
        try await waitForScan(model)
        let root = try XCTUnwrap(model.root)
        let sub = try XCTUnwrap(node("sub", in: root))
        let big = try XCTUnwrap(node("sub/big.bin", in: root))
        let small = try XCTUnwrap(node("sub/small.bin", in: root))
        let bigPath = big.url.path

        try model.trash(big)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bigPath))
        XCTAssertNil(node("sub/big.bin", in: root))
        XCTAssertEqual(sub.size, smallSize)
        XCTAssertEqual(root.size, smallSize + otherSize)
        XCTAssertEqual(root.fileCount, 2)
        XCTAssertEqual(model.lastTrashedName, "big.bin")

        try model.trash(small)
        XCTAssertEqual(root.size, otherSize)

        try model.undoTrash()
        XCTAssertTrue(FileManager.default.fileExists(atPath: small.url.path))
        XCTAssertEqual(model.lastTrashedName, "big.bin")
        try model.undoTrash()
        XCTAssertTrue(FileManager.default.fileExists(atPath: bigPath))
        XCTAssertFalse(model.canUndoTrash)
        XCTAssertEqual(sub.children.map(\.name), ["big.bin", "small.bin"])
        XCTAssertEqual(sub.size, bigSize + smallSize)
        XCTAssertEqual(root.size, bigSize + smallSize + otherSize)
        XCTAssertEqual(root.fileCount, 3)
    }

    func testRootCannotBeTrashed() async throws {
        try write("a.bin", bytes: 10)
        let model = ScanModel()
        model.scan(folder)
        try await waitForScan(model)
        XCTAssertThrowsError(try model.trash(model.root!))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    /// Where the model put each item it still holds for undo. Read by reflection so tests add nothing to ScanModel.
    private static func trashLocations(_ model: ScanModel) -> [URL] {
        // @Observable stores the property as "_trashed".
        guard let stack = Mirror(reflecting: model).children.first(where: { $0.label == "_trashed" })?.value else {
            XCTFail("ScanModel no longer has a 'trashed' stack; update this helper")
            return []
        }
        return Mirror(reflecting: stack).children.compactMap { entry in
            Mirror(reflecting: entry.value).children.first { $0.label == "inTrash" }?.value as? URL
        }
    }

    /// Puts back everything a test trashed. Whatever still can't go back is removed from the Trash,
    /// but only by the exact Trash locations the model recorded for this test's own trash calls.
    private static func cleanUp(_ model: ScanModel) {
        let locations = trashLocations(model)
        while model.canUndoTrash {
            do { try model.undoTrash() } catch { break }
        }
        for url in locations {
            var info = stat()
            if lstat(url.path, &info) == 0 { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Puts the test folder back the way the put-back tests found it, then cleans up the Trash.
    private func restoreThenCleanUp(_ model: ScanModel, newcomer: String? = nil) {
        let base = folder!
        addTeardownBlock { @MainActor in
            chmod(base.path, 0o755)
            let sub = base.appendingPathComponent("sub"), moved = base.appendingPathComponent("moved")
            if let newcomer, model.canUndoTrash { try? FileManager.default.removeItem(atPath: newcomer) }
            if FileManager.default.fileExists(atPath: moved.path), !FileManager.default.fileExists(atPath: sub.path) {
                try? FileManager.default.moveItem(at: moved, to: sub)
            }
            Self.cleanUp(model)
        }
    }

    func testFailedPutBackKeepsTheUndoAndNeverOverwrites() async throws {
        let size = try write("sub/a.bin", bytes: 40_000)
        let model = ScanModel()
        model.scan(folder)
        try await waitForScan(model)
        let root = try XCTUnwrap(model.root)
        let a = try XCTUnwrap(node("sub/a.bin", in: root))
        let path = a.url.path
        restoreThenCleanUp(model, newcomer: path)
        try model.trash(a)
        XCTAssertEqual(Self.trashLocations(model).count, 1)

        // A new file now has the old name: put-back must fail and leave the new file alone.
        let newcomer = Data("new file".utf8)
        try newcomer.write(to: URL(fileURLWithPath: path))
        XCTAssertThrowsError(try model.undoTrash()) { error in
            XCTAssertTrue((error as? SliceError)?.message.contains("already in its old place") == true, "\(error)")
        }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), newcomer)
        XCTAssertTrue(model.canUndoTrash)
        XCTAssertEqual(model.lastTrashedName, "a.bin")

        // Once the name is free again, the same undo works.
        try FileManager.default.removeItem(atPath: path)
        try model.undoTrash()
        XCTAssertFalse(model.canUndoTrash)
        XCTAssertEqual(allocated(path), size)
        XCTAssertEqual(root.size, size)
    }

    func testPutBackRemakesAMissingFolder() async throws {
        let size = try write("sub/deep/a.bin", bytes: 8_000)
        let model = ScanModel()
        model.scan(folder)
        try await waitForScan(model)
        let root = try XCTUnwrap(model.root)
        let a = try XCTUnwrap(node("sub/deep/a.bin", in: root))
        let path = a.url.path
        restoreThenCleanUp(model)
        try model.trash(a)

        // Both of its old folders are gone.
        try FileManager.default.moveItem(at: folder.appendingPathComponent("sub"), to: folder.appendingPathComponent("moved"))
        try model.undoTrash()
        XCTAssertFalse(model.canUndoTrash)
        XCTAssertEqual(allocated(path), size)
        XCTAssertEqual(root.size, size)
        XCTAssertNotNil(node("sub/deep/a.bin", in: root))
    }

    func testPutBackThatStillFailsNamesTheFolderAndKeepsTheUndo() async throws {
        let size = try write("sub/a.bin", bytes: 8_000)
        let model = ScanModel()
        model.scan(folder)
        try await waitForScan(model)
        let root = try XCTUnwrap(model.root)
        let a = try XCTUnwrap(node("sub/a.bin", in: root))
        let path = a.url.path
        restoreThenCleanUp(model)
        try model.trash(a)

        // Its old folder is gone and can't be made again, because its parent is read-only.
        try FileManager.default.moveItem(at: folder.appendingPathComponent("sub"), to: folder.appendingPathComponent("moved"))
        XCTAssertEqual(chmod(folder.path, 0o555), 0)
        XCTAssertThrowsError(try model.undoTrash()) { error in
            let message = (error as? SliceError)?.message ?? "\(error)"
            XCTAssertTrue(message.contains(URL(fileURLWithPath: path).deletingLastPathComponent().path), message)
        }
        XCTAssertTrue(model.canUndoTrash)

        XCTAssertEqual(chmod(folder.path, 0o755), 0)
        try model.undoTrash()
        XCTAssertFalse(model.canUndoTrash)
        XCTAssertEqual(allocated(path), size)
    }

    func testTrashRefusesWhatIsGoneOrChangedKind() async throws {
        try write("gone.bin", bytes: 1_000)
        try write("swap.bin", bytes: 1_000)
        let keep = try write("keep.bin", bytes: 1_000)
        let model = ScanModel()
        addTeardownBlock { @MainActor in Self.cleanUp(model) }
        model.scan(folder)
        try await waitForScan(model)
        let root = try XCTUnwrap(model.root)
        let total = root.size

        try FileManager.default.removeItem(at: folder.appendingPathComponent("gone.bin"))
        XCTAssertThrowsError(try model.trash(try XCTUnwrap(node("gone.bin", in: root)))) { error in
            XCTAssertTrue((error as? SliceError)?.message.contains("no longer there") == true, "\(error)")
        }

        let swap = folder.appendingPathComponent("swap.bin")
        try FileManager.default.removeItem(at: swap)
        try FileManager.default.createDirectory(at: swap, withIntermediateDirectories: false)
        XCTAssertThrowsError(try model.trash(try XCTUnwrap(node("swap.bin", in: root)))) { error in
            XCTAssertTrue((error as? SliceError)?.message.contains("changed since the scan") == true, "\(error)")
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: swap.path), "the new folder was not trashed")
        XCTAssertFalse(model.canUndoTrash)
        XCTAssertEqual(root.size, total, "refused items stay in the tree")
        XCTAssertEqual(allocated(folder.path + "/keep.bin"), keep)
    }

    /// Set from an observation callback, which must be Sendable.
    private final class Flag: @unchecked Sendable { var fired = false }

    /// Starts watching what an Undo menu item reads, and returns the flag that turns on when it changes.
    private func watchUndo(_ model: ScanModel) -> Flag {
        let flag = Flag()
        withObservationTracking {
            _ = model.canUndoTrash
            _ = model.lastTrashedName
        } onChange: { flag.fired = true }
        return flag
    }

    func testUndoMenuIsToldWhenTheStackFillsAndEmpties() async throws {
        try write("a.bin", bytes: 1_000)
        let model = ScanModel()
        addTeardownBlock { @MainActor in Self.cleanUp(model) }
        model.scan(folder)
        try await waitForScan(model)
        let a = try XCTUnwrap(node("a.bin", in: try XCTUnwrap(model.root)))

        let onTrash = watchUndo(model)
        try model.trash(a)
        XCTAssertTrue(onTrash.fired, "trash must tell the view that Undo is now possible")
        XCTAssertTrue(model.canUndoTrash)

        let onUndo = watchUndo(model)
        try model.undoTrash()
        XCTAssertTrue(onUndo.fired, "the last undo must tell the view that Undo is no longer possible")
        XCTAssertFalse(model.canUndoTrash)
    }

    func testUndoAfterRescanPutsItBackInTheNewTreeOnce() async throws {
        let size = try write("sub/a.bin", bytes: 8_000)
        let other = try write("sub/b.bin", bytes: 2_000)
        let model = ScanModel()
        addTeardownBlock { @MainActor in Self.cleanUp(model) }
        model.scan(folder)
        try await waitForScan(model)
        let a = try XCTUnwrap(node("sub/a.bin", in: try XCTUnwrap(model.root)))
        let path = a.url.path
        try model.trash(a)

        model.scan(folder)
        try await waitForScan(model)
        let root = try XCTUnwrap(model.root)
        let sub = try XCTUnwrap(node("sub", in: root))
        XCTAssertEqual(sub.size, other, "the new scan does not see the trashed file")
        let revision = model.revision

        try model.undoTrash()
        XCTAssertEqual(allocated(path), size)
        XCTAssertEqual(sub.children.filter { $0.name == "a.bin" }.count, 1)
        XCTAssertEqual(sub.children.map(\.name), ["a.bin", "b.bin"], "biggest first")
        XCTAssertEqual(sub.size, size + other)
        XCTAssertEqual(root.size, size + other)
        XCTAssertEqual(root.fileCount, 2)
        XCTAssertGreaterThan(model.revision, revision)
    }

    func testUndoAfterScanningAnotherFolderPutsItBackOnDiskOnly() async throws {
        let size = try write("one/a.bin", bytes: 8_000)
        let other = try write("two/b.bin", bytes: 2_000)
        let model = ScanModel()
        addTeardownBlock { @MainActor in Self.cleanUp(model) }
        model.scan(folder)
        try await waitForScan(model)
        let a = try XCTUnwrap(node("one/a.bin", in: try XCTUnwrap(model.root)))
        let path = a.url.path
        try model.trash(a)

        model.scan(folder.appendingPathComponent("two"))
        try await waitForScan(model)
        let root = try XCTUnwrap(model.root)
        let revision = model.revision

        try model.undoTrash()
        XCTAssertFalse(model.canUndoTrash)
        XCTAssertEqual(allocated(path), size)
        XCTAssertEqual(root.children.map(\.name), ["b.bin"])
        XCTAssertEqual(root.size, other)
        XCTAssertEqual(model.revision, revision, "the tree is untouched")
    }

    func testFileAsRootNamesOnlyTheFile() async throws {
        try write("notes.txt", bytes: 10)
        let model = ScanModel()
        model.scan(folder.appendingPathComponent("notes.txt"))
        try await waitForScan(model)
        XCTAssertEqual(model.state, .failed("Slice measures folders. \"notes.txt\" is a file."))
        XCTAssertNil(model.root)
    }
}
