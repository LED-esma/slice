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

    func testTheListPutsFoldersNotScannedYetFirstByName() {
        func closed(_ name: String) -> FileNode { let n = FileNode(name: name, isDirectory: true, size: 0); n.mark(.notScanned); return n }
        let a = file("A", 5_000_000), b = file("B", 9_000_000)
        XCTAssertEqual(SunburstLayout.listOrder([a, closed("Desktop"), b, closed("Documents")]).map(\.name),
                       ["Desktop", "Documents", "B", "A"])
        XCTAssertEqual(SunburstLayout.listOrder([a, b]).map(\.name), ["B", "A"])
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

    // MARK: Colors that stay put

    private func hues(_ arcs: [SunArc]) -> [String: Double] {
        var result: [String: Double] = [:]
        for arc in arcs where arc.depth == 0 && !arc.tone.neutral { result[arc.node!.name] = arc.tone.hue }
        return result
    }

    private func folders(_ sizes: [Int64]) -> [FileNode] {
        sizes.enumerated().map { folder("f\($0.offset)", [file("x", $0.element)]) }
    }

    func testAnItemKeepsItsColorWhenASiblingIsTrashedAndPutBack() {
        let colors = ColorBook()
        let base = root(folders([500, 300, 200, 100, 80, 60]))
        let before = hues(SunburstLayout.arcs(base: base, colors: colors))
        let biggest = base.children[0]
        base.remove(biggest)
        let after = hues(SunburstLayout.arcs(base: base, colors: colors))
        XCTAssertEqual(after.count, before.count - 1)
        for (name, hue) in after { XCTAssertEqual(hue, before[name], "\(name) changed color after a trash") }
        base.insert(biggest)
        XCTAssertEqual(hues(SunburstLayout.arcs(base: base, colors: colors)), before, "undo puts every color back")
    }

    func testAnItemKeepsItsColorWhenSizesReorder() {
        let colors = ColorBook()
        let small = folder("small", [file("x", 10)]), big = folder("big", [file("y", 90)])
        let before = hues(SunburstLayout.arcs(base: root([big, small]), colors: colors))
        // A fresh tree where "small" is now the biggest, as a scan finds it later.
        let grown = root([folder("small", [file("x", 200)]), folder("big", [file("y", 90)])])
        XCTAssertEqual(hues(SunburstLayout.arcs(base: grown, colors: colors)), before)
    }

    func testColorsSurviveTheSameRootAndClearForADifferentOne() {
        let colors = ColorBook()
        colors.startSession(root: "/a")
        let base = root(folders([500, 300, 200]))
        let first = hues(SunburstLayout.arcs(base: base, colors: colors))
        colors.startSession(root: "/a")
        let reordered = root([folder("f2", [file("x", 900)]), folder("f0", [file("x", 5)]), folder("f1", [file("x", 3)])])
        XCTAssertEqual(hues(SunburstLayout.arcs(base: reordered, colors: colors)), first, "same root keeps colors")
        colors.startSession(root: "/b")
        XCTAssertNotEqual(hues(SunburstLayout.arcs(base: reordered, colors: colors)), first, "a different root starts over")
    }

    func testTheSameFolderScannedAgainGetsTheSameColors() {
        let colors = ColorBook()
        let first = hues(SunburstLayout.arcs(base: root(folders([500, 300, 200, 100, 80])), colors: colors))
        // New FileNode objects with the same names, while the new scan is still running.
        let again = root(folders([20, 300, 5, 100, 80]))
        let during = hues(SunburstLayout.arcs(base: again, colors: colors, remember: false))
        for (name, hue) in during { XCTAssertEqual(hue, first[name], "\(name) changed color while scanning again") }
        XCTAssertEqual(hues(SunburstLayout.arcs(base: root(folders([500, 300, 200, 100, 80])), colors: colors)), first)
    }

    func testColorsGivenWhileScanningAreDecidedByTheFinalSizes() {
        let colors = ColorBook()
        // Mid-scan the last folder looks small; the colors given then are not kept.
        _ = SunburstLayout.arcs(base: root([folder("a", [file("x", 50)]), folder("b", [file("y", 40)])]),
                                colors: colors, remember: false)
        let done = hues(SunburstLayout.arcs(base: root([folder("b", [file("y", 400)]), folder("a", [file("x", 50)])]),
                                            colors: colors))
        XCTAssertEqual(done["b"], ColorBook.hues[0], "the biggest folder at the end gets the first color")
    }

    func testTheLargerChildrenAllGetClearlyDifferentHues() {
        func distance(_ a: Double, _ b: Double) -> Double { let d = abs(a - b); return min(d, 1 - d) }
        let palette = ColorBook.hues
        for i in palette.indices { for j in palette.indices where j > i {
            XCTAssertGreaterThanOrEqual(distance(palette[i], palette[j]), ColorBook.minimumDistance - 1e-9)
        } }
        XCTAssertGreaterThanOrEqual(ColorBook.minimumDistance, 0.08, "at least 29 degrees apart")

        // Fourteen folders like the tester's: the biggest ones never share a hue, whatever was trashed before.
        let colors = ColorBook()
        let base = root(folders((0..<14).map { 1_000 - Int64($0) * 60 }))
        _ = SunburstLayout.arcs(base: base, colors: colors)
        base.remove(base.children[2])
        let arcs = SunburstLayout.arcs(base: base, colors: colors).filter { $0.depth == 0 }
        let top = arcs.prefix(palette.count - 1).map(\.tone.hue)
        XCTAssertEqual(Set(top).count, top.count, "the larger direct children all differ")
        XCTAssertEqual(Set(arcs.map { "\($0.tone.hue) \($0.tone.level)" }).count, arcs.count,
                       "no two of the fourteen folders look the same")
        for (a, b) in zip(arcs, arcs.dropFirst()) {
            XCTAssertGreaterThanOrEqual(distance(a.tone.hue, b.tone.hue), ColorBook.minimumDistance - 1e-9,
                                        "\(a.node!.name) and \(b.node!.name) sit side by side")
        }
    }

    func testPastEightFoldersTheHuesGoRoundAgainInPale() {
        let nested = folder("f8", [folder("in", [folder("deeper", [file("x", 500)])])])
        let base = root(folders((0..<8).map { 1_000 - Int64($0) * 10 }) + [nested])
        let arcs = SunburstLayout.arcs(base: base)
        let first = arcs.first { $0.node?.name == "f0" }!, ninth = arcs.first { $0.node === nested }!
        XCTAssertEqual(ninth.tone.hue, first.tone.hue, "the ninth folder starts the hues again")
        XCTAssertGreaterThan(ninth.tone.level, first.tone.level, "and is paler than the first")
        // Its own rings still get lighter going out, and never lighter than a full color's outer ring.
        let family = arcs.filter { SunburstLayout.generations(from: nested, to: $0.owner) != nil }
        XCTAssertEqual(family.map(\.tone.level), [3, 3, 4])
        XCTAssertLessThan(family.map(\.tone.level).max()!, SunburstLayout.rings)
    }

    func testAnOpenedFolderLeadsWithTheColorItShowed() {
        let colors = ColorBook()
        let target = folder("target", [folder("big", [file("b", 60)]), folder("small", [file("s", 20)])])
        let base = root([folder("other", [file("o", 900)]), target])
        let shown = SunburstLayout.arcs(base: base, colors: colors).first { $0.node === target }!.tone
        XCTAssertNotEqual(shown.hue, ColorBook.hues[0], "the second folder is not the first color")

        colors.open(target.path, showing: shown.hue)
        let own = SunburstLayout.arcs(base: target, colors: colors)
        XCTAssertEqual(own.first { $0.node?.name == "big" }!.tone.hue, shown.hue, "its biggest item keeps its color")
        XCTAssertNotEqual(own.first { $0.node?.name == "small" }!.tone.hue, shown.hue)
        // The zoom's last frame is that same layout, and going back up changes nothing.
        let combined = SunburstLayout.arcs(base: base, detail: target, colors: colors)
        for arc in own { XCTAssertEqual(combined.first { $0.key == arc.key }!.detailTone, arc.tone) }
        XCTAssertEqual(combined.first { $0.node === target }!.tone, shown)
    }

    func testEveryArcStandsOutFromTheWindowInLightAndDark() {
        func luminance(_ c: (red: Double, green: Double, blue: Double)) -> Double {
            func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue)
        }
        func contrast(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
        let white = 1.0, darkWindow = luminance((0.15, 0.15, 0.15))
        for level in 0..<SunburstLayout.rings {
            var tones = ColorBook.hues.map { Tone(hue: $0, level: level, neutral: false) }
            tones.append(.neutral(level))
            for tone in tones {
                XCTAssertGreaterThanOrEqual(contrast(luminance(tone.rgb(dark: false)), white), 1.6, "\(tone) light")
                XCTAssertGreaterThanOrEqual(contrast(luminance(tone.rgb(dark: true)), darkWindow), 2.2, "\(tone) dark")
            }
        }
    }

    // MARK: The window around the chart

    @MainActor func testHoverCountsOnlyWhileTheWindowIsKey() {
        let model = ScanModel()
        model.scan(URL(fileURLWithPath: "/var/empty"))
        let browser = Browser(model: model)
        let row = file("row", 10)
        model.root?.setChildren([row])
        browser.pointer(inRow: row, inside: true)
        XCTAssertNil(browser.hovered, "a background window does not follow the pointer")
        browser.windowIsKey = true
        XCTAssertEqual(browser.hovered, .node(row), "becoming key picks up the row under the pointer")
        browser.windowIsKey = false
        XCTAssertNil(browser.hovered, "losing key clears it")
        browser.pointer(inRow: row, inside: false)
        browser.windowIsKey = true
        XCTAssertNil(browser.hovered, "the pointer left while the window was in the background")
        browser.pointer(inRow: row, inside: true)
        browser.windowIsKey = false
        model.root?.setChildren([])
        browser.windowIsKey = true
        XCTAssertNil(browser.hovered, "a row trashed while the window was in the background is not hovered")
    }

    @MainActor func testAFolderIsFoundAgainByPathInANewTree() {
        let deep = folder("deep", [file("item", 10)])
        let base = root([folder("a", [deep]), file("b", 5)])
        XCTAssertTrue(Browser.node(at: "/tmp/root/a/deep/item", in: base) === deep.children[0])
        XCTAssertTrue(Browser.node(at: "/tmp/root/a/deep", in: base) === deep)
        XCTAssertTrue(Browser.node(at: "/tmp/root", in: base) === base)
        XCTAssertNil(Browser.node(at: "/tmp/root/a/gone", in: base))
        XCTAssertTrue(Browser.node(at: "/tmp/root/a/deep/gone", in: base, orDeepestFound: true) === deep,
                      "while scanning, the deepest folder the new tree has so far")
        XCTAssertNil(Browser.node(at: "/elsewhere/a", in: base))
    }
}

private func XCTAssertEqual(_ a: [Double], _ b: [Double], accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, file: file, line: line)
    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
}
