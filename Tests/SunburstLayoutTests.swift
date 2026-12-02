import XCTest

/// The ring chart's pure logic: angles, merging, depth, color, hit testing and the zoom window.
final class SunburstLayoutTests: XCTestCase {
    private func folder(_ name: String, _ children: [FileNode]) -> FileNode {
        let node = FileNode(name: name, isDirectory: true, size: 0)
        node.setChildren(children)
        node.finish()
        return node
    }

    private func file(_ name: String, _ size: Int64) -> FileNode {
        FileNode(name: name, isDirectory: false, size: size)
    }

    private func root(_ children: [FileNode]) -> FileNode {
        let root = FileNode(root: URL(fileURLWithPath: "/tmp/root"))
        root.setChildren(children)
        root.finish()
        return root
    }

    func testFirstRingSplitsTheTurnBySize() {
        let base = root([file("a", 60), file("b", 30), file("c", 10)])
        let arcs = SunburstLayout.arcs(base: base)
        XCTAssertEqual(arcs.map(\.node?.name), ["a", "b", "c"])
        XCTAssertEqual(arcs.map(\.start), [0, 0.6, 0.9], accuracy: 1e-9)
        XCTAssertEqual(arcs.map(\.end), [0.6, 0.9, 1.0], accuracy: 1e-9)
        XCTAssertTrue(arcs.allSatisfy { $0.depth == 0 })
    }

    func testSliversMergeIntoOneSmallerItemsArcPerFolder() {
        let base = root([file("big", 100_000)] + (0..<5).map { file("tiny\($0)", 1) })
        let arcs = SunburstLayout.arcs(base: base)
        XCTAssertEqual(arcs.count, 1, "five tiny files add up to less than half a degree, so nothing is drawn for them")

        let many = root([file("big", 10_000)] + (0..<40).map { file("tiny\($0)", 1) })
        let merged = SunburstLayout.arcs(base: many)
        XCTAssertEqual(merged.count, 2)
        let smaller = merged[1]
        XCTAssertEqual(smaller.kind, .smaller)
        XCTAssertNil(smaller.node)
        XCTAssertEqual(smaller.count, 40)
        XCTAssertEqual(smaller.size, 40)
        XCTAssertTrue(smaller.tone.neutral)
        XCTAssertEqual(smaller.end, 1, accuracy: 1e-9)
    }

    func testStopsFiveRingsDeep() {
        var node: FileNode = file("leaf", 10)
        for level in (0..<8).reversed() { node = folder("f\(level)", [node]) }
        let arcs = SunburstLayout.arcs(base: root([node]))
        XCTAssertEqual(arcs.map(\.depth).max(), SunburstLayout.rings - 1)
        XCTAssertEqual(arcs.count, SunburstLayout.rings)
    }

    func testDescendantsKeepTheirTopFolderHueAndGetLighter() {
        let a = folder("a", [folder("a1", [file("x", 50)])])
        let b = folder("b", [file("y", 40)])
        let arcs = SunburstLayout.arcs(base: root([a, b]))
        let hueA = arcs.first { $0.node === a }!.tone.hue
        let hueB = arcs.first { $0.node === b }!.tone.hue
        XCTAssertNotEqual(hueA, hueB)
        for arc in arcs where arc.node.map({ SunburstLayout.generations(from: a, to: $0) != nil }) == true {
            XCTAssertEqual(arc.tone.hue, hueA)
            XCTAssertEqual(arc.tone.level, arc.depth)
        }
        for dark in [false, true] {
            let near = Tone(hue: hueA, level: 0, neutral: false).rgb(dark: dark)
            let far = Tone(hue: hueA, level: 3, neutral: false).rgb(dark: dark)
            XCTAssertGreaterThan(far.red + far.green + far.blue, near.red + near.green + near.blue,
                                 "deeper rings are lighter (dark: \(dark))")
        }
    }

    func testCurrentlyScanningTopLevelIsSortedForDisplay() {
        let small = file("small", 5), big = file("big", 50), mid = file("mid", 20)
        XCTAssertEqual(SunburstLayout.biggestFirst([small, big, mid]).map(\.name), ["big", "mid", "small"])
        let sorted = [big, mid, small]
        XCTAssertTrue(SunburstLayout.biggestFirst(sorted).elementsEqual(sorted, by: ===))
    }

    /// A zoom animates through one layout of the upper folder; its last frame must match the lower folder's own layout.
    func testZoomEndFrameMatchesTheFolderOwnLayout() {
        let deep = folder("deep", [file("d1", 30), file("d2", 10)])
        let target = folder("target", [deep, file("t1", 20)])
        let other = folder("other", [file("o1", 900)])
        let base = root([other, target])

        let own = SunburstLayout.arcs(base: target)
        let combined = SunburstLayout.arcs(base: base, detail: target)
        let targetArc = combined.first { $0.node === target }!
        let window = ChartWindow(start: targetArc.start, end: targetArc.end, shift: 1)
        let inside = combined.filter { arc in
            arc.depth >= 1 && SunburstLayout.generations(from: target, to: arc.owner) != nil
        }
        XCTAssertEqual(inside.count, own.count)
        for arc in own {
            let match = inside.first { $0.key == arc.key }!
            XCTAssertEqual(window.map(match.start), arc.start, accuracy: 1e-9)
            XCTAssertEqual(window.map(match.end), arc.end, accuracy: 1e-9)
            XCTAssertEqual(Double(match.depth) - window.shift, Double(arc.depth))
            XCTAssertEqual(match.detailTone, arc.tone)
        }
    }

    func testHitTestingByAngleAndRadius() {
        let geometry = RingGeometry(size: CGSize(width: 224, height: 224), inset: 12)
        XCTAssertEqual(geometry.radius, 100)
        XCTAssertEqual(geometry.hole, 30)
        XCTAssertEqual(geometry.ringWidth, 14)
        let c = geometry.center
        XCTAssertEqual(geometry.spot(at: c), .center)
        XCTAssertNil(geometry.spot(at: CGPoint(x: c.x + 101, y: c.y)))
        guard case .ring(0, let top) = geometry.spot(at: CGPoint(x: c.x, y: c.y - 35)) else { return XCTFail() }
        XCTAssertEqual(top, 0, accuracy: 1e-9)
        guard case .ring(1, let right) = geometry.spot(at: CGPoint(x: c.x + 50, y: c.y)) else { return XCTFail() }
        XCTAssertEqual(right, 0.25, accuracy: 1e-9, "screen y grows down, so right of center is a quarter turn clockwise")
        guard case .ring(4, let bottom) = geometry.spot(at: CGPoint(x: c.x, y: c.y + 99)) else { return XCTFail() }
        XCTAssertEqual(bottom, 0.5, accuracy: 1e-9)

        let base = root([file("a", 75), file("b", 25)])
        let arcs = SunburstLayout.arcs(base: base)
        XCTAssertEqual(SunburstLayout.arc(ring: 0, fraction: 0.8, in: arcs)?.node?.name, "b")
        XCTAssertEqual(SunburstLayout.arc(ring: 0, fraction: 0.1, in: arcs)?.node?.name, "a")
        XCTAssertNil(SunburstLayout.arc(ring: 1, fraction: 0.1, in: arcs))
    }

    func testWindowMapsAndClampsAngles() {
        let window = ChartWindow(start: 0.25, end: 0.75, shift: 1)
        XCTAssertEqual(window.map(0.5), 0.5, accuracy: 1e-9)
        XCTAssertEqual(window.map(0.25), 0, accuracy: 1e-9)
        XCTAssertEqual(window.map(0.1), 0)
        XCTAssertEqual(window.map(0.9), 1)
        let half = ChartWindow.lerp(ChartWindow(), window, 0.5)
        XCTAssertEqual(half, ChartWindow(start: 0.125, end: 0.875, shift: 0.5))
        XCTAssertEqual(easeInOut(0), 0)
        XCTAssertEqual(easeInOut(1), 1)
        XCTAssertEqual(easeInOut(0.5), 0.5, accuracy: 1e-9)
    }

    func testTheActionTargetIsTheSelectionInsideTheCenterFolder() {
        let deep = file("deep", 10)
        let inner = folder("inner", [deep])
        let other = file("other", 5)
        let base = root([folder("a", [inner]), other])
        let a = base.children.first { $0.name == "a" }!
        XCTAssertTrue(SunburstLayout.target(selected: deep, focus: base) === deep, "a deep item is a target")
        XCTAssertTrue(SunburstLayout.target(selected: other, focus: base) === other)
        XCTAssertNil(SunburstLayout.target(selected: nil, focus: base))
        XCTAssertNil(SunburstLayout.target(selected: base, focus: base), "the folder in the center is never the target")
        XCTAssertNil(SunburstLayout.target(selected: other, focus: a), "outside the center folder, so not drawn")
        base.remove(other)
        XCTAssertNil(SunburstLayout.target(selected: other, focus: base), "trashed, so no longer in the tree")
    }

    func testTheMarkedArcFallsBackToSmallerItemsThenTheNearestDrawnFolder() {
        let tiny = file("tiny0", 1)
        let base = root([file("big", 10_000), tiny] + (1..<40).map { file("tiny\($0)", 1) })
        let arcs = SunburstLayout.arcs(base: base)
        let big = base.children.first { $0.name == "big" }!
        XCTAssertTrue(SunburstLayout.markedArc(for: big, in: arcs)?.node === big)
        XCTAssertEqual(SunburstLayout.markedArc(for: tiny, in: arcs)?.kind, .smaller)

        var leaf: FileNode = file("leaf", 10)
        for level in (0..<8).reversed() { leaf = folder("f\(level)", [leaf]) }
        let deepBase = root([leaf])
        var bottom = deepBase.children[0]
        while let next = bottom.children.first { bottom = next }
        let deepArcs = SunburstLayout.arcs(base: deepBase)
        XCTAssertEqual(SunburstLayout.markedArc(for: bottom, in: deepArcs)?.depth, SunburstLayout.rings - 1,
                       "too deep to draw: its outermost drawn folder is marked")
    }

    func testHitTestingDuringAMorphUsesWhereArcsAreDrawnNotWhereTheyEnd() {
        let base = root([file("a", 50), file("b", 30), file("c", 20)])
        let old = SunburstLayout.arcs(base: base)
        base.remove(base.children.first { $0.name == "c" }!)
        let new = SunburstLayout.arcs(base: base)
        // b slides from 0.5...0.8 to 0.625...1; a grows from 0...0.5 to 0...0.625; c shrinks away.
        guard let morph = ArcMorph(from: old, to: new) else { return XCTFail("a change should animate") }
        XCTAssertEqual(SunburstLayout.arc(ring: 0, fraction: 0.55, in: new)?.node?.name, "a")
        XCTAssertEqual(morph.arc(ring: 0, fraction: 0.55, in: new, at: 0)?.node?.name, "b",
                       "at the start b is still drawn there, so b is hit, not where the final layout puts a")
        XCTAssertEqual(morph.arc(ring: 0, fraction: 0.55, in: new, at: 1)?.node?.name, "a")
        XCTAssertNil(morph.arc(ring: 0, fraction: 0.9, in: new, at: 0), "the leaving arc is drawn there; it is never hit")
        XCTAssertEqual(morph.arc(ring: 0, fraction: 0.9, in: new, at: 1)?.node?.name, "b")
        XCTAssertNil(ArcMorph(from: new, to: new), "nothing moved, nothing to animate")
    }
}

private func XCTAssertEqual(_ a: [Double], _ b: [Double], accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, file: file, line: line)
    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
}
