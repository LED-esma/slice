import SwiftUI

/// The folder in the center, item by item, biggest first.
struct ItemList: View {
    @Environment(ScanModel.self) private var model
    @Environment(Browser.self) private var browser
    @FocusState private var focused: Bool

    var body: some View {
        let _ = model.revision
        let focus = browser.focus
        let children = SunburstLayout.biggestFirst(focus?.children ?? [])
        if children.isEmpty {
            empty
        } else {
            let total = max(focus?.size ?? 0, 1)
            let tones = browser.tones()
            List(selection: selection(in: children)) {
                ForEach(children) { node in
                    let measuring = browser.isMeasuring(node)
                    ItemRow(name: node.name, size: Wording.rowSize(of: node, measuring: measuring),
                            share: Double(node.size) / Double(total),
                            tone: tones[ObjectIdentifier(node)] ?? .neutral(0), isFolder: node.isDirectory,
                            measuring: measuring, hover: browser.hoverMark(for: node),
                            scan: node.status == .notScanned && !measuring
                                ? ScanButton(enabled: browser.canScan(node)) { browser.scanFolder(node) } : nil)
                        .tag(ObjectIdentifier(node))
                        .onHover { inside in browser.pointer(inRow: node, inside: inside) }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .focused($focused)
            .onAppear { focused = true }
            .contextMenu(forSelectionType: ObjectIdentifier.self) { ids in
                if let node = node(ids.first, in: children) { ItemActions(node: node) }
            } primaryAction: { ids in
                if let node = node(ids.first, in: children) { browser.zoom(into: node) }
            }
        }
    }

    private func node(_ id: ObjectIdentifier?, in children: [FileNode]) -> FileNode? {
        guard let id else { return nil }
        return children.first { ObjectIdentifier($0) == id }
    }

    private func selection(in children: [FileNode]) -> Binding<ObjectIdentifier?> {
        Binding {
            guard let selected = browser.selected, selected.parent === browser.focus else { return nil }
            return ObjectIdentifier(selected)
        } set: { id in
            browser.selected = node(id, in: children)
        }
    }

    /// A folder with nothing in it. (An empty scanned folder fills the whole window instead.)
    private var empty: some View {
        Group {
            if model.state == .scanning {
                ProgressView().controlSize(.small)
            } else {
                Text("No items")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The Scan button on a row for a folder the scan left closed.
private struct ScanButton {
    let enabled: Bool
    let action: () -> Void
}

private struct ItemRow: View {
    @Environment(\.colorScheme) private var colorScheme
    let name: String
    let size: Wording.RowSize
    let share: Double
    let tone: Tone
    let isFolder: Bool
    let measuring: Bool
    /// Read only here, so a hover change redraws this row and not the list.
    let hover: HoverMark
    /// Only on a folder the scan left closed.
    let scan: ScanButton?

    var body: some View {
        let (r, g, b) = tone.rgb(dark: colorScheme == .dark)
        let color = Color(red: r, green: g, blue: b)
        let unknown = size == .notScanned || size == .scanning
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                // A size not known yet gets an outline in place of a color.
                if unknown {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1.2, dash: [2.5, 1.5]))
                        .frame(width: 12, height: 12)
                } else {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(color.opacity(measuring ? 0.5 : 1))
                        .frame(width: 12, height: 12)
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        if measuring { ProgressView().controlSize(.mini) }
                        Text(size.text)
                            .monospacedDigit()
                            .foregroundStyle(measuring && !unknown ? .tertiary : .secondary)
                    }
                    ShareBar(share: share, color: color)
                        .opacity(unknown ? 0 : 1)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isFolder ? "\(name), folder" : name)
            .accessibilityValue(unknown || size == .noAccess ? size.text
                                : "\(size.text), \(share.formatted(.percent.precision(.fractionLength(0))))")
            if let scan {
                Button("Scan", action: scan.action)
                    .controlSize(.small)
                    .disabled(!scan.enabled)
                    .accessibilityLabel("Scan \(name)")
            } else {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .opacity(isFolder && !unknown && size != .noAccess ? 1 : 0)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(hover.on ? 0.07 : 0)))
        .contentShape(Rectangle())
    }
}

/// A thin bar for an item's share of the folder.
private struct ShareBar: View {
    let share: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            Capsule()
                .fill(.quaternary)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(color)
                        .frame(width: share > 0 ? max(proxy.size.width * share, 3) : 0)
                }
        }
        .frame(height: 3)
    }
}

/// Actions on one item, for the context menus of the chart and the list.
struct ItemActions: View {
    @Environment(Browser.self) private var browser
    let node: FileNode

    var body: some View {
        if browser.canZoom(into: node) {
            Button("Zoom In") { browser.zoom(into: node) }
        }
        if node.status == .notScanned {
            Button("Scan") { browser.scanFolder(node) }
                .disabled(!browser.canScan(node))
        }
        Button("Show in Finder") { browser.reveal(node) }
        Divider()
        Button("Move to Trash") { browser.trash(node) }
            .disabled(!browser.canTrash(node))
    }
}

/// Where you are: every folder from the scanned one down to the one in the center.
struct PathBar: View {
    @Environment(ScanModel.self) private var model
    @Environment(Browser.self) private var browser

    var body: some View {
        let chain = folders
        // Scrolls only when the path is wider than the window, and then shows its end.
        GeometryReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(chain.enumerated()), id: \.offset) { index, node in
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        PathButton(node: node, isCurrent: index == chain.count - 1, isRoot: index == 0)
                    }
                }
                .padding(.horizontal, 12)
                .frame(minWidth: proxy.size.width, minHeight: proxy.size.height, alignment: .leading)
            }
            .defaultScrollAnchor(.trailing)
        }
        .frame(height: 38)
    }

    private var folders: [FileNode] {
        var chain: [FileNode] = []
        var node = browser.focus
        while let n = node {
            chain.append(n)
            if n === model.root { break }
            node = n.parent
        }
        return chain.reversed()
    }
}

private struct PathButton: View {
    @Environment(Browser.self) private var browser
    let node: FileNode
    let isCurrent: Bool
    let isRoot: Bool
    @State private var hovering = false

    var body: some View {
        Button { browser.zoom(into: node) } label: {
            HStack(spacing: 5) {
                if isRoot {
                    Image(systemName: node.path == "/" ? "internaldrive" : "folder")
                        .foregroundStyle(.secondary)
                }
                Text(node.name)
                    .fontWeight(isCurrent ? .semibold : .regular)
                    .foregroundStyle(isCurrent ? .primary : .secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(hovering && !isCurrent ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
