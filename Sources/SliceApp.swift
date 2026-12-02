import SwiftUI

@main
struct SliceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // One window: there is one scan, so a second window would only show the same thing.
        Window("Slice", id: "main") {
            ContentView()
                .environment(delegate.model)
                .environment(delegate.browser)
        }
        .defaultSize(width: 1080, height: 700)
        .commands { SliceCommands(model: delegate.model, browser: delegate.browser) }
    }
}

/// The menu bar. Every keyboard shortcut lives here and nowhere else.
struct SliceCommands: Commands {
    let model: ScanModel
    let browser: Browser

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Choose Folder…") { browser.chooseFolder() }
                .keyboardShortcut("o")
            Button("Scan Again") { browser.scanAgain() }
                .keyboardShortcut("r")
                .disabled(model.root == nil || model.state == .scanning)
            Button("Stop") { model.cancel() }
                .keyboardShortcut(".")
                .disabled(model.state != .scanning)
            Divider()
            Button("Show in Finder") { if let node = browser.target { browser.reveal(node) } }
                .disabled(browser.target == nil)
            Button("Move to Trash") { if let node = browser.target { browser.trash(node) } }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(browser.target.map { !browser.canTrash($0) } ?? true)
        }
        CommandGroup(replacing: .undoRedo) {
            Button(model.canUndoTrash ? "Undo Move to Trash" : "Undo") { browser.undo() }
                .keyboardShortcut("z")
                .disabled(!model.canUndoTrash)
        }
        CommandGroup(before: .toolbar) {
            Button("Zoom In") { if let node = browser.target { browser.zoom(into: node) } }
                .keyboardShortcut(.downArrow)
                .disabled(browser.target.map { !browser.canZoom(into: $0) } ?? true)
            Button("Go Up") { browser.goUp() }
                .keyboardShortcut(.upArrow)
                .disabled(!browser.canGoUp)
            Divider()
        }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = ScanModel()
    lazy var browser = Browser(model: model)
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
