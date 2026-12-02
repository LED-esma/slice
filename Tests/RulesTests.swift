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

    func testMissingRootMessage() {
        XCTAssertEqual(SliceError.cannotScan("/nope", errno: ENOENT).message, "This folder does not exist: /nope")
        XCTAssertEqual(SliceError.cannotScan("/x", errno: EACCES).message, "Slice can't read this folder: /x")
    }
}
