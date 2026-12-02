import SwiftUI

@main
struct SliceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(delegate.model)
                .frame(minWidth: 600, minHeight: 400)
        }
        .defaultSize(width: 800, height: 560)
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = ScanModel()
    /// A folder given with `--scan <path>`. When set, nothing else is scanned.
    private let scanArgument = AppDelegate.scanPath(in: CommandLine.arguments)
    private var openedFolder = false

    /// The path after `--scan`, if any.
    static func scanPath(in arguments: [String]) -> String? {
        guard let i = arguments.firstIndex(of: "--scan"), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    /// A folder opened on the app: `open -a Slice <folder>` or dropped on the Dock icon.
    /// Arrives before applicationDidFinishLaunching when it is what launched the app.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard scanArgument == nil, let folder = urls.last else { return }
        openedFolder = true
        model.scan(folder)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let path = scanArgument {
            model.scan(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        } else if !openedFolder {
            model.scan(FileManager.default.homeDirectoryForCurrentUser)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
