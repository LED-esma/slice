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
                .disabled(model.root == nil || model.state == .scanning || browser.showsStart)
            Button("Stop") { model.cancel() }
                .keyboardShortcut(".")
                .disabled(model.state != .scanning)
            Divider()
            // The same as the Scan button on the selected row.
            Button("Scan Folder") { if let node = browser.target { browser.scanFolder(node) } }
                .disabled(browser.target.map { !browser.canScan($0) } ?? true)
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
            Button("Back") { browser.goToStart() }
                .keyboardShortcut("[")
                .disabled(browser.showsStart)
            Divider()
        }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = ScanModel(traceOpens: LaunchRules.traceOpens(arguments: CommandLine.arguments,
                                                             environment: ProcessInfo.processInfo.environment))
    lazy var browser = Browser(model: model)
    /// A folder given with `--scan <path>`. When set, nothing else is scanned.
    private let scanArgument = LaunchRules.scanPath(in: CommandLine.arguments)

    /// A folder opened on the app: `open -a Slice <folder>` or dropped on the Dock icon.
    /// Arrives before applicationDidFinishLaunching when it is what launched the app.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard scanArgument == nil, let folder = urls.last else { return }
        model.scan(folder)
    }

    /// Nothing is scanned at launch unless a folder was given; otherwise the window shows where to start.
    func applicationDidFinishLaunching(_ notification: Notification) {
        model.checkFullDiskAccess()
        model.refreshPlaces()
        if let path = scanArgument {
            model.scan(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
