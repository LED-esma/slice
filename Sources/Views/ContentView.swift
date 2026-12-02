import SwiftUI

/// The Slice window: the ring chart and its path bar on the left, the list on the right, the status line below.
struct ContentView: View {
    @Environment(ScanModel.self) private var model
    @Environment(Browser.self) private var browser

    var body: some View {
        Group {
            if model.root != nil {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            PathBar()
                            SunburstView()
                                .padding(.horizontal, 20)
                                .padding(.bottom, 20)
                        }
                        .overlay(alignment: .bottom) { NoticeBar().padding(.bottom, 18) }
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
        .navigationTitle(model.root?.name ?? "Slice")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Choose Folder", systemImage: "folder") { browser.chooseFolder() }
                Button("Scan Again", systemImage: "arrow.clockwise") { browser.scanAgain() }
                    .disabled(model.root == nil || model.state == .scanning)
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

/// One line about the whole scan: progress while it runs, totals and free space when it is done.
private struct StatusBar: View {
    @Environment(ScanModel.self) private var model
    @Environment(Browser.self) private var browser

    var body: some View {
        let _ = model.revision
        HStack(spacing: 10) {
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
                    Label(model.unreadableCount == 1 ? "1 folder could not be read"
                          : "\(model.unreadableCount.formatted()) folders could not be read",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                if model.volumeTotal > 0 {
                    Text("\(formatBytes(model.volumeFree)) free of \(formatBytes(model.volumeTotal))")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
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
        .font(.callout)
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(.bar)
    }

    private var totals: String {
        let size = formatBytes(model.root?.size ?? 0)
        guard let root = model.root, !root.children.isEmpty else { return "No items" }
        let count = root.fileCount
        return "\(size) in \(count == 1 ? "1 file" : "\(count.formatted()) files")"
    }
}

/// The quiet bar after a Move to Trash, with Undo; a trash error shows here too.
private struct NoticeBar: View {
    @Environment(Browser.self) private var browser
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let notice = browser.notice {
                HStack(spacing: 12) {
                    switch notice {
                    case .trashed(let name):
                        Image(systemName: "trash")
                            .foregroundStyle(.secondary)
                        Text("Moved \(name) to Trash")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Undo") { browser.undo() }
                            .buttonStyle(.borderless)
                            .fontWeight(.semibold)
                    case .failed(let message):
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(message)
                            .lineLimit(2)
                        Button("Close", systemImage: "xmark") { browser.dismissNotice() }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, 14)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
                .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
                .frame(maxWidth: 460)
                .padding(.horizontal, 20)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: browser.notice)
    }
}
