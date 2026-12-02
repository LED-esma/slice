import XCTest

/// The window's own logic: what a row says, how full a disk reads, when the start screen shows,
/// and what a folder the scan left closed may do.
final class WindowLogicTests: XCTestCase {
    private func folder(_ name: String, _ status: FileNode.Status = .scanned, size: Int64 = 0) -> FileNode {
        let node = FileNode(name: name, isDirectory: true, size: size)
        node.mark(status)
        return node
    }

    // MARK: Words

    func testARowSaysWhatIsKnownAboutItsSize() {
        XCTAssertEqual(Wording.rowSize(of: folder("Desktop", .notScanned), measuring: false).text, "Not scanned")
        XCTAssertEqual(Wording.rowSize(of: folder("Desktop", .notScanned), measuring: true).text, "Scanning")
        XCTAssertEqual(Wording.rowSize(of: folder("Mail", .unreadable), measuring: false).text, "No access")
        XCTAssertEqual(Wording.rowSize(of: folder("Empty"), measuring: false).text, "Empty")
        XCTAssertEqual(Wording.rowSize(of: folder("Music", size: 2_000_000), measuring: false), .size("2 MB"))
        XCTAssertEqual(Wording.rowSize(of: folder("Music", size: 0), measuring: true), .counting("0 bytes"),
                       "a folder still being counted shows its running size, never Empty")
    }

    func testAWholeDiskSaysHowMuchOfItsUsedSpaceWasMeasured() {
        let disk = Place(name: "Macintosh HD", url: URL(fileURLWithPath: "/"), kind: .startupDisk, total: 500_000_000_000, free: 64_000_000_000)
        let stick = Place(name: "Stick", url: URL(fileURLWithPath: "/Volumes/Stick"), kind: .volume, total: 1, free: 0)
        let home = Place(name: "me", url: URL(fileURLWithPath: "/Users/me"), kind: .homeFolder, total: nil, free: nil)
        let places = [disk, home, stick]
        let used = Wording.usedSpace(rootPath: "/", places: places, total: 500_000_000_000, free: 64_000_000_000)
        XCTAssertEqual(used, 436_000_000_000)
        XCTAssertEqual(Wording.totals(size: 291_210_000_000, files: 900_000, isEmpty: false, used: used),
                       "291.21 GB measured of 436 GB used")
        XCTAssertNotNil(Wording.usedSpace(rootPath: "/Volumes/Stick", places: places, total: 10, free: 4), "another volume too")
        XCTAssertNil(Wording.usedSpace(rootPath: "/Users/me", places: places, total: 500, free: 64), "the home folder is not a disk")
        XCTAssertNil(Wording.usedSpace(rootPath: "/Users/me/Music", places: places, total: 500, free: 64), "nor is a plain folder")
        XCTAssertEqual(Wording.totals(size: 2_000_000, files: 1_234, isEmpty: false, used: nil), "2 MB in 1,234 files")
        XCTAssertEqual(Wording.totals(size: 2_000, files: 1, isEmpty: false, used: nil), "2 KB in 1 file")
        XCTAssertEqual(Wording.totals(size: 0, files: 0, isEmpty: true, used: 400), "No items")
    }

    func testAFolderLeftClosedSaysWhereItIs() {
        let root = FileNode(root: URL(fileURLWithPath: "/Users/me"))
        let library = folder("Library"), mail = folder("Mail", .notScanned), desktop = folder("Desktop", .notScanned)
        root.setChildren([library, desktop])
        library.setChildren([mail])
        XCTAssertEqual(Wording.location(of: mail, rootTitle: "me"), "Library")
        XCTAssertEqual(Wording.location(of: desktop, rootTitle: "me"), "me", "a folder at the top names the scan")
        let photos = folder("Photos Library.photoslibrary", .notScanned), old = folder("Old")
        library.setChildren([mail, old])
        old.setChildren([photos])
        XCTAssertEqual(Wording.location(of: photos, rootTitle: "me"), "Library/Old")
    }

    func testADiskBarShowsTheUsedShareAndSaysUsedAndFree() {
        let half = Wording.capacity(total: 500_000_000_000, free: 250_000_000_000)
        XCTAssertEqual(half?.used ?? -1, 0.5, accuracy: 1e-9)
        XCTAssertEqual(half?.text, "250 GB used, 250 GB free")
        XCTAssertNil(Wording.capacity(total: nil, free: nil), "the home folder has no bar")
        XCTAssertNil(Wording.capacity(total: 0, free: 0), "a disk that reports no size has no bar")
        XCTAssertEqual(Wording.capacity(total: 100, free: 150)?.used, 0, "more free than total reads as empty")
        XCTAssertEqual(Wording.capacity(total: 100, free: -5)?.used, 1, "negative free space reads as full")
    }

    func testCountsReadAsPlainWords() {
        XCTAssertEqual(Wording.notScanned(1), "1 folder not scanned")
        XCTAssertEqual(Wording.notScanned(3), "3 folders not scanned")
        XCTAssertEqual(Wording.unreadable(1), "1 folder could not be read")
        XCTAssertEqual(Wording.unreadable(1200), "1,200 folders could not be read")
    }

    func testEachPlaceHasItsOwnIcon() {
        XCTAssertEqual(Wording.symbol(for: .startupDisk), "internaldrive")
        XCTAssertEqual(Wording.symbol(for: .homeFolder), "house")
        XCTAssertEqual(Wording.symbol(for: .volume), "externaldrive")
    }

    func testOnlyALocalFolderCanBeDropped() {
        XCTAssertTrue(Wording.canScanDropped(isFileURL: true, isDirectory: true))
        XCTAssertFalse(Wording.canScanDropped(isFileURL: true, isDirectory: false), "a file")
        XCTAssertFalse(Wording.canScanDropped(isFileURL: true, isDirectory: nil), "unreadable")
        XCTAssertFalse(Wording.canScanDropped(isFileURL: false, isDirectory: true), "a web address")
    }

    func testTheTitleNamesTheStartupDiskForAWholeDiskScan() {
        let places = [Place(name: "Home", url: URL(fileURLWithPath: "/Users/me"), kind: .homeFolder, total: nil, free: nil),
                      Place(name: "Macintosh HD", url: URL(fileURLWithPath: "/"), kind: .startupDisk, total: 1, free: 1)]
        XCTAssertEqual(Wording.windowTitle(rootName: "/", places: places), "Macintosh HD")
        XCTAssertEqual(Wording.windowTitle(rootName: "/", places: []), "/")
        XCTAssertEqual(Wording.windowTitle(rootName: "me", places: places), "me")
        XCTAssertEqual(Wording.windowTitle(rootName: nil, places: places), "Slice")
    }

    // MARK: Chart

    func testAFolderLeftClosedHasNoSliceAndIsNotASmallerItem() {
        let closed = folder("Desktop", .notScanned)
        let base = FileNode(root: URL(fileURLWithPath: "/tmp/root"))
        base.setChildren([FileNode(name: "big", isDirectory: false, size: 10_000)]
                         + (0..<40).map { FileNode(name: "tiny\($0)", isDirectory: false, size: 1) } + [closed])
        base.finish()
        let arcs = SunburstLayout.arcs(base: base)
        XCTAssertNil(arcs.first { $0.node === closed })
        XCTAssertEqual(arcs.first { $0.kind == .smaller }?.count, 40, "the closed folder is not counted as a smaller item")
        XCTAssertNil(SunburstLayout.markedArc(for: closed, in: arcs), "selecting it outlines nothing in the chart")
    }

    // MARK: Browser

    @MainActor func testTheStartScreenShowsUntilAScanAndAfterBack() {
        let model = ScanModel(protected: ProtectedFolders.none, fullDiskAccessProbe: { false })
        let browser = Browser(model: model)
        XCTAssertTrue(browser.showsStart, "nothing scanned yet")
        browser.scan(URL(fileURLWithPath: "/var/empty"))
        XCTAssertFalse(browser.showsStart)
        XCTAssertNotNil(browser.focus)
        browser.goToStart()
        XCTAssertTrue(browser.showsStart)
        XCTAssertNil(browser.focus, "the menus have nothing to act on from the start screen")
        XCTAssertNotEqual(model.state, .scanning, "Back stops a running scan")
        browser.scan(URL(fileURLWithPath: "/var/empty"))
        XCTAssertFalse(browser.showsStart, "picking something leaves the start screen")
        browser.goToStart()
        model.scan(URL(fileURLWithPath: "/var/empty"))
        XCTAssertFalse(browser.showsStart, "a folder opened on the app from outside the window shows too")
    }

    @MainActor func testOnlyAClosedFolderCanBeScannedOnRequest() {
        let model = ScanModel(protected: ProtectedFolders.none, fullDiskAccessProbe: { false })
        let browser = Browser(model: model)
        browser.scan(URL(fileURLWithPath: "/var/empty"))
        let closed = folder("Desktop", .notScanned), open = folder("Music", size: 10)
        model.root?.setChildren([open, closed])
        XCTAssertFalse(browser.canScan(closed), "not while a scan is running")
        model.cancel()
        XCTAssertTrue(browser.canScan(closed))
        XCTAssertFalse(browser.canScan(open))
    }

    @MainActor func testSelectingAFolderCentersItsParentAndIgnoresAnOldTree() {
        let model = ScanModel(protected: ProtectedFolders.none, fullDiskAccessProbe: { false })
        let browser = Browser(model: model)
        browser.scan(URL(fileURLWithPath: "/var/empty"))
        let library = folder("Library"), mail = folder("Mail", .notScanned)
        model.root?.setChildren([library])
        library.setChildren([mail])
        model.cancel()
        browser.select(mail)
        XCTAssertTrue(browser.focus === library, "the folder that holds it goes to the center")
        XCTAssertTrue(browser.selected === mail)

        browser.scan(URL(fileURLWithPath: "/var/empty"))
        model.cancel()
        let newRoot = model.root
        browser.select(mail)
        XCTAssertTrue(browser.focus === newRoot, "a folder from the old tree changes nothing")
        XCTAssertNil(browser.selected)
    }

    @MainActor func testTheStartScreenStaysOffWhenANewScanReplacesTheTree() {
        let model = ScanModel(protected: ProtectedFolders.none, fullDiskAccessProbe: { false })
        let browser = Browser(model: model)
        browser.scan(URL(fileURLWithPath: "/var/empty"))
        browser.goToStart()
        XCTAssertTrue(browser.showsStart)
        browser.scan(URL(fileURLWithPath: "/var/empty"))
        XCTAssertFalse(browser.showsStart)
    }

    @MainActor func testAFolderLeftClosedCanBeShownButNotTrashedOrOpened() {
        let model = ScanModel(protected: ProtectedFolders.none, fullDiskAccessProbe: { false })
        let browser = Browser(model: model)
        browser.scan(URL(fileURLWithPath: "/var/empty"))
        let closed = folder("Desktop", .notScanned)
        let locked = folder("Mail", .unreadable)
        let open = folder("Music", size: 10)
        open.setChildren([FileNode(name: "a", isDirectory: false, size: 10)])
        model.root?.setChildren([open, closed, locked])
        XCTAssertFalse(browser.canTrash(closed), "Move to Trash is off for a folder left closed")
        XCTAssertFalse(browser.canZoom(into: closed))
        XCTAssertFalse(browser.isMeasuring(closed), "a closed folder is not taken for one being counted")
        XCTAssertFalse(browser.canZoom(into: locked), "nothing to see inside a folder that could not be read")
        XCTAssertTrue(browser.canTrash(locked))
        XCTAssertTrue(browser.canZoom(into: open))
    }
}
