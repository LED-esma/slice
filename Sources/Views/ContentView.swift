import SwiftUI

/// Placeholder that proves the engine is wired. The next job replaces it with the real window.
struct ContentView: View {
    @Environment(ScanModel.self) private var model

    var body: some View {
        let _ = model.revision
        VStack(alignment: .leading, spacing: 8) {
            Text(status).font(.headline)
            if let root = model.root {
                Text("\(root.path): \(bytes(root.size)), \(root.fileCount) files")
                    .foregroundStyle(.secondary)
                List(root.children.prefix(50)) { child in
                    HStack {
                        Text(child.name)
                        Spacer()
                        Text(bytes(child.size)).monospacedDigit()
                    }
                }
            }
        }
        .padding()
    }

    private var status: String {
        switch model.state {
        case .idle: "Idle"
        case .scanning: "Scanning \(model.scannedCount) items"
        case .done: "Done: \(model.scannedCount) items, \(model.unreadableCount) unreadable folders"
        case .failed(let message): message
        }
    }

    private func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}
