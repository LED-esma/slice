import SwiftUI

/// The Slice window: the start screen, or the ring chart and its path bar on the left, the list on the right,
/// the status line below.
struct ContentView: View {
    @Environment(ScanModel.self) private var model
    @Environment(Browser.self) private var browser
    @State private var dropping = false

    var body: some View {
        Group {
            if browser.showsStart {
                StartScreen()
            } else if let root = model.root, model.state == .done, root.children.isEmpty {
                EmptyFolder(name: root.name)
            } else if model.root != nil {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            PathBar()
                            SunburstView()
                                .padding(.horizontal, 20)
                                .padding(.bottom, 20)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        Divider()
                        ItemList()
                            .frame(width: 300)
                    }
                    Divider()
                    StatusBar()
                }
            } else {
                Unavailable()
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .background(.background)
        .navigationTitle(browser.showsStart ? "Slice" : Wording.windowTitle(rootName: model.root?.name, places: model.places))
        .toolbar {
            // The start screen has its own way to choose, so it shows no toolbar buttons.
            if !browser.showsStart {
                ToolbarItem(placement: .navigation) {
                    Button("Back", systemImage: "chevron.backward") { browser.goToStart() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Choose Folder", systemImage: "folder") { browser.chooseFolder() }
                    Button("Scan Again", systemImage: "arrow.clockwise") { browser.scanAgain() }
                        .disabled(model.root == nil || model.state == .scanning)
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            browser.scanDropped(urls)
        } isTargeted: { dropping = $0 }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// No tree to show: the scan failed, or nothing has been scanned.
private struct Unavailable: View {
    @Environment(ScanModel.self) private var model
    @Environment(Browser.self) private var browser

    var body: some View {
        ContentUnavailableView {
            if case .failed(let message) = model.state {
                Label(message, systemImage: "exclamationmark.triangle")
            } else {
                Label("No folder", systemImage: "folder")
            }
        } actions: {
            Button("Choose Folder") { browser.chooseFolder() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
    }
}

/// The scanned folder holds nothing: its name, one plain line, and the one thing to do next.
private struct EmptyFolder: View {
    @Environment(Browser.self) private var browser
    let name: String

    var body: some View {
        ContentUnavailableView {
            Label(name, systemImage: "folder")
        } description: {
            Text("Empty")
        } actions: {
            Button("Choose Folder") { browser.chooseFolder() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
    }
}

/// One line about the whole scan: progress while it runs, totals and free space when it is done.
private struct StatusBar: View {
    @Environment(ScanModel.self) private var model
    @Environment(Browser.self) private var browser
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let notice = browser.notice {
                NoticeLine(notice: notice)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            } else {
                scanLine
                    .transition(.opacity)
            }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .frame(height: 38)
        .frame(maxWidth: .infinity)
        .clipped()
        .background(.bar)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: browser.notice)
    }

    private var scanLine: some View {
        let _ = model.revision
        return HStack(spacing: 10) {
            switch model.state {
            case .scanning:
                ProgressView().controlSize(.small)
                Text("\(model.scannedCount.formatted()) items")
                    .monospacedDigit()
                Text(model.currentPath)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 12)
                Button("Stop") { model.cancel() }
            case .done:
                Text(totals)
                if model.unreadableCount > 0 {
                    Label(Wording.unreadable(model.unreadableCount), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                let notScanned = model.notScannedFolders()
                if !notScanned.isEmpty && !model.hasFullDiskAccess {
                    NotScannedNote(folders: notScanned)
                        .layoutPriority(1)
                }
                Spacer(minLength: 12)
                if model.volumeTotal > 0 {
                    // In a narrow window the free space goes first: the start screen shows it too.
                    ViewThatFits(in: .horizontal) {
                        Text("\(formatBytes(model.volumeFree)) free of \(formatBytes(model.volumeTotal))")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Color.clear.frame(width: 0, height: 0)
                    }
                    .layoutPriority(-1)
                }
            case .idle:
                Text("Stopped. \(totals) so far")
                    .lineLimit(1)
                Spacer(minLength: 12)
                Button("Scan Again") { browser.scanAgain() }
                    .buttonStyle(.borderedProminent)
            case .failed:
                Spacer()
            }
        }
    }

    private var totals: String {
        guard let root = model.root else { return "No items" }
        return Wording.totals(size: root.size, files: root.fileCount, isEmpty: root.children.isEmpty,
                              used: Wording.usedSpace(rootPath: root.path, places: model.places,
                                                      total: model.volumeTotal, free: model.volumeFree))
    }
}

/// The status line after a Move to Trash, with Undo; a trash error shows here too.
private struct NoticeLine: View {
    @Environment(Browser.self) private var browser
    let notice: Browser.Notice

    var body: some View {
        HStack(spacing: 10) {
            switch notice {
            case .trashed(let name):
                Image(systemName: "trash")
                    .foregroundStyle(.secondary)
                Text("Moved \(name) to Trash")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 12)
                Button("Undo") { browser.undo() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(message)
                Spacer(minLength: 12)
                Button("Close", systemImage: "xmark") { browser.dismissNotice() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// How many protected folders the scan left closed, which ones (each to scan or find in the list),
/// and the way to let Slice measure them all.
private struct NotScannedNote: View {
    @Environment(ScanModel.self) private var model
    @Environment(Browser.self) private var browser
    let folders: [FileNode]
    @State private var showsFolders = false
    @State private var showsAccess = false
    @State private var settingsFailed = false

    var body: some View {
        HStack(spacing: 8) {
            Button { showsFolders = true } label: {
                HStack(spacing: 4) {
                    Text(Wording.notScanned(folders.count))
                    Image(systemName: "chevron.up")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .popover(isPresented: $showsFolders, arrowEdge: .top) {
                NotScannedList(folders: folders) { showsFolders = false }
            }
            Button("Full Disk Access…") { showsAccess = true }
                .controlSize(.small)
                .fixedSize()
                .popover(isPresented: $showsAccess, arrowEdge: .top) { access }
        }
    }

    private var access: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Full Disk Access")
                .font(.headline)
            Text("Lets Slice measure every folder without asking each time.")
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Image(systemName: "gear")
                Text("Privacy & Security, Full Disk Access")
            }
            .font(.callout)
            .foregroundStyle(settingsFailed ? .primary : .secondary)
            HStack {
                Button("Quit and Reopen") { browser.quitAndReopen() }
                Spacer()
                Button("Open System Settings") { settingsFailed = !model.openFullDiskAccessSettings() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.top, 4)
        }
        .padding(16)
        .frame(width: 340)
    }
}

/// The folders the scan left closed: each one's name and where it is, a Scan button, and a click on the
/// name finds it in the list.
private struct NotScannedList: View {
    @Environment(ScanModel.self) private var model
    @Environment(Browser.self) private var browser
    let folders: [FileNode]
    let close: () -> Void

    var body: some View {
        let rootTitle = Wording.windowTitle(rootName: model.root?.name, places: model.places)
        ScrollView {
            VStack(spacing: 0) {
                ForEach(folders) { node in
                    let measuring = model.isMeasuring(node)
                    HStack(spacing: 8) {
                        Button {
                            browser.select(node)
                            close()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "folder")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(node.name)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(Wording.location(of: node, rootTitle: rootTitle))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityLabel("\(node.name), in \(Wording.location(of: node, rootTitle: rootTitle))")
                        .help(node.path)
                        if measuring {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text(Wording.RowSize.scanning.text)
                                    .foregroundStyle(.secondary)
                            }
                            .font(.callout)
                        } else {
                            Button("Scan") { browser.scanFolder(node) }
                                .controlSize(.small)
                                .disabled(!browser.canScan(node))
                                .accessibilityLabel("Scan \(node.name)")
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                }
            }
            .padding(.vertical, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 340)
        .frame(maxHeight: 360)
        .fixedSize(horizontal: false, vertical: true)
    }
}
