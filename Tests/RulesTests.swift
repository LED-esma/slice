import XCTest

final class RulesTests: XCTestCase {
    func testInsertionIndexKeepsBiggestFirst() {
        XCTAssertEqual(FileNode.insertionIndex(for: 5, in: []), 0)
        XCTAssertEqual(FileNode.insertionIndex(for: 50, in: [40, 30]), 0)
        XCTAssertEqual(FileNode.insertionIndex(for: 35, in: [40, 30]), 1)
        XCTAssertEqual(FileNode.insertionIndex(for: 1, in: [40, 30]), 2)
        XCTAssertEqual(FileNode.insertionIndex(for: 30, in: [40, 30, 30, 10]), 3, "ties go after equals")
    }

    func testRemoveAndInsertUpdateEveryFolderAbove() {
        let root = FileNode(root: URL(fileURLWithPath: "/tmp/x"))
        let folder = FileNode(name: "a", isDirectory: true, size: 0)
        let big = FileNode(name: "big", isDirectory: false, size: 100)
        let small = FileNode(name: "small", isDirectory: false, size: 10)
        folder.setChildren([small, big]); folder.finish()
        root.setChildren([folder]); root.finish()
        XCTAssertEqual(folder.children.map(\.name), ["big", "small"])
        XCTAssertEqual(root.size, 110); XCTAssertEqual(root.fileCount, 2)
        XCTAssertEqual(big.url.path, "/tmp/x/a/big")

        folder.remove(big)
        XCTAssertNil(big.parent)
        XCTAssertEqual(folder.size, 10); XCTAssertEqual(root.size, 10); XCTAssertEqual(root.fileCount, 1)

        folder.insert(big)
        XCTAssertEqual(folder.children.map(\.name), ["big", "small"])
        XCTAssertEqual(root.size, 110); XCTAssertEqual(root.fileCount, 2)
        XCTAssertTrue(big.topmost === root)
    }

    func testRootSlashSkipsDataMirrorAndVolumes() {
        let rules = ScanRules.forRoot("/", rootDevice: 1, dataDevice: 2)
        XCTAssertTrue(rules.shouldDescend(path: "/Users", device: 2), "firmlinked folders live on the Data volume")
        XCTAssertTrue(rules.shouldDescend(path: "/System", device: 1))
        XCTAssertFalse(rules.shouldDescend(path: "/System/Volumes/Data", device: 2))
        XCTAssertFalse(rules.shouldDescend(path: "/Volumes", device: 1))
        XCTAssertFalse(rules.shouldDescend(path: "/dev", device: 3), "other volumes are not entered")
    }

    func testOtherRootsStayOnTheirVolume() {
        let rules = ScanRules.forRoot("/Users/me", rootDevice: 2, dataDevice: nil)
        XCTAssertTrue(rules.shouldDescend(path: "/Users/me/Volumes", device: 2))
        XCTAssertFalse(rules.shouldDescend(path: "/Users/me/mnt", device: 7))
    }

    func testTrashRefusals() {
        let root = FileNode(root: URL(fileURLWithPath: "/tmp/x"))
        let folder = FileNode(name: "a", isDirectory: true, size: 0)
        let file = FileNode(name: "f", isDirectory: false, size: 1)
        root.setChildren([folder, file])
        XCTAssertNotNil(TrashRules.refusal(for: root, root: root, pending: []))
        XCTAssertNotNil(TrashRules.refusal(for: folder, root: root, pending: [ObjectIdentifier(folder)]))
        XCTAssertNotNil(TrashRules.refusal(for: FileNode(name: "z", isDirectory: false, size: 1), root: root, pending: []))
        XCTAssertNil(TrashRules.refusal(for: file, root: root, pending: [ObjectIdentifier(folder)]))
    }

    func testDiskRefusals() {
        let file = FileNode(name: "f", isDirectory: false, size: 1)
        let folder = FileNode(name: "d", isDirectory: true, size: 0)
        XCTAssertNil(TrashRules.diskRefusal(for: file, onDisk: .notFolder))
        XCTAssertNil(TrashRules.diskRefusal(for: folder, onDisk: .folder))
        XCTAssertEqual(TrashRules.diskRefusal(for: file, onDisk: nil)?.message, "f is no longer there. Scan again to update.")
        XCTAssertEqual(TrashRules.diskRefusal(for: file, onDisk: .folder)?.message, "f has changed since the scan. Scan again to update.")
        XCTAssertNotNil(TrashRules.diskRefusal(for: folder, onDisk: .notFolder))
    }

    func testMissingRootMessage() {
        XCTAssertEqual(SliceError.cannotScan("/nope", errno: ENOENT).message, "This folder does not exist: /nope")
        XCTAssertEqual(SliceError.cannotScan("/x", errno: EACCES).message, "Slice can't read this folder: /x")
        XCTAssertEqual(SliceError.notAFolder("/Users/me/Downloads/a very long name.dmg").message,
                       "Slice measures folders. \"a very long name.dmg\" is a file.")
    }

    func testPutBackFolderFindsTheOldFolderByPath() {
        let root = FileNode(root: URL(fileURLWithPath: "/tmp/x"))
        let a = FileNode(name: "a", isDirectory: true, size: 0)
        let b = FileNode(name: "b", isDirectory: true, size: 0)
        let there = FileNode(name: "there", isDirectory: false, size: 1)
        b.setChildren([there]); b.finish()
        a.setChildren([b]); a.finish()
        root.setChildren([a]); root.finish()

        XCTAssertTrue(TrashRules.putBackFolder(for: "/tmp/x/a/b/f", root: root, pending: [], scanning: false) === b)
        XCTAssertTrue(TrashRules.putBackFolder(for: "/tmp/x/f", root: root, pending: [], scanning: false) === root)
        XCTAssertNil(TrashRules.putBackFolder(for: "/tmp/x/a/b/f", root: nil, pending: [], scanning: false))
        XCTAssertNil(TrashRules.putBackFolder(for: "/tmp/y/a/f", root: root, pending: [], scanning: false), "another folder is scanned")
        XCTAssertNil(TrashRules.putBackFolder(for: "/tmp/xa/f", root: root, pending: [], scanning: false), "a name that only starts the same")
        XCTAssertNil(TrashRules.putBackFolder(for: "/tmp/x", root: root, pending: [], scanning: false), "the root itself")
        XCTAssertNil(TrashRules.putBackFolder(for: "/tmp/x/a/gone/f", root: root, pending: [], scanning: false), "folder not in the tree")
        XCTAssertNil(TrashRules.putBackFolder(for: "/tmp/x/a/b/there/f", root: root, pending: [], scanning: false), "a file is not a folder")
        XCTAssertNil(TrashRules.putBackFolder(for: "/tmp/x/a/b/there", root: root, pending: [], scanning: false), "never listed twice")
        XCTAssertNil(TrashRules.putBackFolder(for: "/tmp/x/a/b/f", root: root, pending: [ObjectIdentifier(a)], scanning: true), "still being measured")
        XCTAssertTrue(TrashRules.putBackFolder(for: "/tmp/x/a/b/f", root: root, pending: [], scanning: true) === b, "a finished folder during a scan")
        XCTAssertNil(TrashRules.putBackFolder(for: "/tmp/x/f", root: root, pending: [], scanning: true), "the root's list is replaced during a scan")
    }

    // MARK: Protected folders

    private let protected = ProtectedFolders.standard(home: "/Users/me", volumes: ["/Volumes/USB"])

    func testProtectedFoldersIgnoreHowAccentsAreSpelled() {
        let composed = "/Users/jos\u{E9}", decomposed = "/Users/jose\u{301}"
        let rules = ProtectedFolders.standard(home: composed, volumes: [])
        XCTAssertTrue(rules.contains(decomposed + "/Documents"))
        XCTAssertTrue(rules.contains(composed + "/Documents"))
        XCTAssertTrue(ProtectedFolders.standard(home: decomposed, volumes: []).contains(composed + "/Desktop"))
    }

    func testProtectedFoldersMatchWholeNames() {
        XCTAssertTrue(protected.contains("/Users/me/Documents"))
        XCTAssertFalse(protected.contains("/Users/me/Documents2"), "a name that only starts the same")
        XCTAssertFalse(protected.contains("/Users/me/Documents/Projects"), "only the folder itself is deferred")
        XCTAssertFalse(protected.contains("/Users/other/Desktop"), "another user's folders are not on the list")
        XCTAssertTrue(protected.contains("/Users/me/Library/Mobile Documents"))
        XCTAssertTrue(protected.contains("/Users/me/Pictures/Photos Library.photoslibrary"))
        XCTAssertTrue(protected.contains("/Users/me/Pictures/old/Trip.photoslibrary"), "at any depth under Pictures")
        XCTAssertFalse(protected.contains("/Users/me/Pictures2/Trip.photoslibrary"))
        XCTAssertTrue(protected.contains("/Volumes/USB"))

        var allowed = protected
        allowed.allowed = ["/Users/me/Desktop"]
        XCTAssertFalse(allowed.contains("/Users/me/Desktop"), "a folder scanned on request is entered next time")
        XCTAssertTrue(allowed.contains("/Users/me/Documents"))
    }

    func testDiskAndHomeRootsDeferTheSameFoldersByFullPath() {
        for (root, device) in [("/", Int32(1)), ("/Users", 2), ("/Users/me", 2), ("/Users/me/Library", 2)] {
            let rules = ScanRules.forRoot(root, rootDevice: device, dataDevice: 2, protected: protected)
            XCTAssertEqual(rules.descent(path: "/Users/me/Library/Containers", device: 2), .deferred, root)
            XCTAssertEqual(rules.descent(path: "/Users/me/Library/Preferences", device: 2), .enter, root)
            if root != "/Users/me/Library" {
                XCTAssertEqual(rules.descent(path: "/Users/me/Desktop", device: 2), .deferred, root)
                XCTAssertEqual(rules.descent(path: "/Users/me/Documents2", device: 2), .enter, root)
            }
        }
        let slash = ScanRules.forRoot("/", rootDevice: 1, dataDevice: 2, protected: protected)
        XCTAssertEqual(slash.descent(path: "/Volumes", device: 1), .skip, "/Volumes stays skipped")
        let volumes = ScanRules.forRoot("/Volumes", rootDevice: 1, dataDevice: nil, protected: protected)
        XCTAssertEqual(volumes.descent(path: "/Volumes/USB", device: 9), .deferred, "an external volume is marked, not opened")
    }

    func testARootThatIsProtectedOrInsideOneIsScannedFully() {
        for root in ["/Users/me/Downloads", "/Users/me/Documents/Projects", "/Users/me/Pictures/P.photoslibrary/originals",
                     "/Volumes/USB"] {
            let rules = ScanRules.forRoot(root, rootDevice: 2, dataDevice: nil, protected: protected)
            XCTAssertEqual(rules.deferred, .none, root)
            XCTAssertTrue(protected.encloses(root), root)
        }
        XCTAssertFalse(protected.encloses("/Users/me/Documents2"))
        XCTAssertFalse(protected.encloses("/Users/me"))
    }

    func testOnlyRootsThatCanReachAProtectedFolderNeedTheList() {
        XCTAssertTrue(protected.mayDefer(below: "/"))
        XCTAssertTrue(protected.mayDefer(below: "/Users/me"))
        XCTAssertTrue(protected.mayDefer(below: "/Users/me/Pictures/old"), "a photo library could be inside")
        XCTAssertFalse(protected.mayDefer(below: "/Users/me/Music"))
        XCTAssertFalse(protected.mayDefer(below: "/private/var/folders/x"))
    }

    func testProtectedFoldersMatchInAnyCase() {
        XCTAssertTrue(protected.contains("/users/ME/desktop"))
        XCTAssertTrue(protected.contains("/Users/me/LIBRARY/containers"))
        XCTAssertTrue(protected.contains("/Users/me/pictures/Trip.PHOTOSLIBRARY"))
        XCTAssertFalse(protected.contains("/users/me/documents2"), "whole names still")
        XCTAssertTrue(protected.encloses("/USERS/me/Documents/Projects"))
        XCTAssertTrue(protected.mayDefer(below: "/users/ME"))
        let rules = ScanRules.forRoot("/users/ME", rootDevice: 2, dataDevice: nil, protected: protected)
        XCTAssertEqual(rules.descent(path: "/users/ME/Desktop", device: 2), .deferred)

        var allowed = protected
        allowed.allowed = ["/USERS/ME/DESKTOP"]
        XCTAssertFalse(allowed.contains("/Users/me/Desktop"), "consent saved in another case still counts")
    }

    func testOnlyFoldersNotVolumesMayBeRemembered() {
        XCTAssertTrue(protected.canRemember("/Users/me/Desktop"))
        XCTAssertFalse(protected.canRemember("/Volumes/USB"), "another disk may be mounted there later")
        XCTAssertFalse(protected.canRemember("/volumes/usb"))
    }

    func testTheMountTableNamesTheStartupDiskWithoutCapacity() {
        let volumes = Places.mountedVolumes(readingCapacity: false)
        let disk = volumes.first(where: \.isRoot)
        XCTAssertEqual(disk?.url.path, "/")
        XCTAssertNil(disk?.total, "capacity is not read when not asked for")
        XCTAssertFalse(volumes.contains { $0.url.path == "/System/Volumes/Data" }, "hidden system volumes are left out")
    }

    func testSavedAllowedFoldersKeepOnlyFullPaths() {
        XCTAssertEqual(AllowedFolders.read(["/Users/me/Desktop", "relative", 7, "/Volumes/USB"]), ["/Users/me/Desktop", "/Volumes/USB"])
        XCTAssertEqual(AllowedFolders.read("not a list"), [])
        XCTAssertEqual(AllowedFolders.read(nil), [])
    }

    func testScanOnRequestRefusals() {
        let root = FileNode(root: URL(fileURLWithPath: "/tmp/x"))
        let folder = FileNode(name: "Desktop", isDirectory: true, size: 0)
        root.setChildren([folder])
        XCTAssertEqual(AllowedFolders.refusal(for: folder, root: root, scanning: true)?.message,
                       "Slice is still scanning. Try again when it finishes.")
        XCTAssertNil(AllowedFolders.refusal(for: folder, root: root, scanning: false))
        XCTAssertNotNil(AllowedFolders.refusal(for: root, root: root, scanning: false))
        XCTAssertNotNil(AllowedFolders.refusal(for: folder, root: nil, scanning: false))
    }

    func testANotScannedFolderCannotGoToTheTrash() {
        let root = FileNode(root: URL(fileURLWithPath: "/tmp/x"))
        let folder = FileNode(name: "Desktop", isDirectory: true, size: 0)
        folder.mark(.notScanned)
        root.setChildren([folder])
        XCTAssertEqual(TrashRules.refusal(for: folder, root: root, pending: [])?.message,
                       "Desktop has not been measured yet. Scan it first.")
    }

    // MARK: Launch and places

    func testLaunchWithNoArgumentsScansNothing() {
        XCTAssertNil(LaunchRules.scanPath(in: ["/Applications/Slice.app/Contents/MacOS/Slice"]))
        XCTAssertNil(LaunchRules.scanPath(in: ["Slice", "--scan"]))
        XCTAssertEqual(LaunchRules.scanPath(in: ["Slice", "--scan", "~/x"]), "~/x")
        XCTAssertTrue(LaunchRules.traceOpens(arguments: ["Slice", "--trace-opens"], environment: [:]))
        XCTAssertTrue(LaunchRules.traceOpens(arguments: ["Slice"], environment: ["SLICE_TRACE_OPENS": "1"]))
        XCTAssertFalse(LaunchRules.traceOpens(arguments: ["Slice"], environment: [:]))
    }

    func testPlacesListDiskThenHomeThenLocalVolumes() {
        func volume(_ path: String, root: Bool = false, local: Bool = true) -> VolumeFacts {
            VolumeFacts(url: URL(fileURLWithPath: path), name: path == "/" ? "Macintosh HD" : (path as NSString).lastPathComponent,
                        isRoot: root, isLocal: local, isInternal: root, total: 100, free: 40)
        }
        let volumes = [volume("/Volumes/Zip"), volume("/Volumes/Share", local: false), volume("/", root: true), volume("/Volumes/Backup")]
        let places = Places.list(volumes: volumes, home: URL(fileURLWithPath: "/Users/me"))
        XCTAssertEqual(places.map(\.name), ["Macintosh HD", "me", "Backup", "Zip"])
        XCTAssertEqual(places.map(\.kind), [.startupDisk, .homeFolder, .volume, .volume])
        XCTAssertEqual(places[0].total, 100)
        XCTAssertNil(places[1].free)
        XCTAssertEqual(Places.guardedVolumePaths(volumes), ["/Volumes/Zip", "/Volumes/Share", "/Volumes/Backup"])
    }
}
