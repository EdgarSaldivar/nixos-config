import SwiftUI

@main
struct AmonDinApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @State private var panel = Panel()

    var body: some SwiftUI.Scene {
        Window("Amon Dîn", id: "panel") {
            PanelWindow(panel: panel).frame(minWidth: 900, minHeight: 680).preferredColorScheme(.dark)
                .onAppear { delegate.panel = panel }
        }
        .defaultSize(width: 1040, height: 760)
        .windowToolbarStyle(.unified)
    }
}

/// Closing the window ends the app: it has nothing to do without one. But not in
/// the middle of a command, which would stop halfway, such as a Play that took
/// the card and never opened the game. It then waits, and says so if it failed.
@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    weak var panel: Panel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let panel, !panel.busy.isEmpty else { return .terminateNow }
        let old = Set(panel.notes.map(\.id))
        panel.idle = {
            let failed = panel.notes.filter { $0.trouble && !old.contains($0.id) }
            if !failed.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Not everything worked"
                alert.informativeText = failed.map(\.text).joined(separator: "\n")
                sender.activate()
                alert.runModal()
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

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
