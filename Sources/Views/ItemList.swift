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
            empty(isRoot: focus === model.root)
        } else {
            let total = max(focus?.size ?? 0, 1)
            let tones = Dictionary(browser.arcs().lazy.filter { $0.depth == 0 && $0.node != nil }
                .map { (ObjectIdentifier($0.node!), $0.tone) }, uniquingKeysWith: { a, _ in a })
            List(selection: selection(in: children)) {
                ForEach(children) { node in
                    ItemRow(name: node.name, size: node.size, share: Double(node.size) / Double(total),
                            tone: tones[ObjectIdentifier(node)] ?? .neutral(0), isFolder: node.isDirectory,
                            measuring: browser.isMeasuring(node), hovered: browser.hovered == .node(node))
                        .tag(ObjectIdentifier(node))
                        .onHover { inside in
                            if inside {
                                browser.hovered = .node(node)
                            } else if browser.hovered == .node(node) {
                                browser.hovered = nil
                            }
                        }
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

    @ViewBuilder private func empty(isRoot: Bool) -> some View {
        VStack(spacing: 12) {
            if model.state == .scanning {
                ProgressView().controlSize(.small)
            } else {
                Text("This folder is empty")
                    .foregroundStyle(.secondary)
                if isRoot {
                    Button("Choose Folder") { browser.chooseFolder() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ItemRow: View {
    @Environment(\.colorScheme) private var colorScheme
    let name: String
    let size: Int64
    let share: Double
    let tone: Tone
    let isFolder: Bool
    let measuring: Bool
    let hovered: Bool

    var body: some View {
        let (r, g, b) = tone.rgb(dark: colorScheme == .dark)
        let color = Color(red: r, green: g, blue: b)
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 3)
                .fill(color.opacity(measuring ? 0.5 : 1))
                .frame(width: 12, height: 12)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if measuring { ProgressView().controlSize(.mini) }
                    Text(formatBytes(size))
                        .monospacedDigit()
                        .foregroundStyle(measuring ? .tertiary : .secondary)
                }
                ShareBar(share: share, color: color)
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .opacity(isFolder ? 1 : 0)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(hovered ? 0.07 : 0)))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isFolder ? "\(name), folder" : name)
        .accessibilityValue("\(formatBytes(size)), \(share.formatted(.percent.precision(.fractionLength(0))))")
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
