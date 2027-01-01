import SwiftUI

@main
struct AmonDinApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @State private var panel = Panel()

    var body: some SwiftUI.Scene {
        Window("Amon Dîn", id: "panel") {
            PanelWindow(panel: panel).frame(minWidth: 900, minHeight: 680).preferredColorScheme(.dark)
        }
        .defaultSize(width: 1040, height: 760)
        .windowToolbarStyle(.unified)
    }
}

/// Closing the window ends the app: it has nothing to do without one.
final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    #if DEBUG
    /// AMON_DIN_SHOT=<file.png> draws the window into a file and quits, so the
    /// look can be checked without permission to record the screen.
    func applicationDidFinishLaunching(_ notification: Notification) {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["AMON_DIN_SHOT"] else { return }
        Task {
            try? await Task.sleep(for: .seconds(Double(env["AMON_DIN_SHOT_AFTER"] ?? "") ?? 8))
            if let view = NSApp.windows.first(where: { $0.frame.height > 300 })?.contentView?.superview,
                let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: path))
            }
            NSApp.terminate(nil)
        }
    }
    #endif
}
