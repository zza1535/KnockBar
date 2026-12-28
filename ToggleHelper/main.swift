import AppKit

@MainActor
private final class GestureSwitch: NSObject, NSApplicationDelegate {
    private let hostID = "local.knockbar.EdgeGestures"

    private func hostURL() -> URL? {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: hostID)
            .filter { !$0.isTerminated }.compactMap(\.bundleURL)
        let folder = Bundle.main.bundleURL.deletingLastPathComponent()
        let sibling = folder.appendingPathComponent("轻叩.app", isDirectory: true)
        let enclosing = folder.deletingLastPathComponent().deletingLastPathComponent()
        let installed = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: hostID)
        let candidates = running + [sibling, enclosing] + installed
        return candidates.first { url in
            guard url.pathExtension == "app", let app = Bundle(url: url),
                  app.bundleIdentifier == hostID, let executable = app.executableURL else { return false }
            return FileManager.default.isExecutableFile(atPath: executable.path)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let host = hostURL(), let toggle = URL(string: "knockbar-gestures://toggle") else {
            finish("找不到轻叩。请先打开「轻叩.app」，再试一次。")
            return
        }
        // Address the selected copy explicitly, even if another app handles the scheme.
        let options = NSWorkspace.OpenConfiguration()
        options.activates = false
        options.addsToRecentItems = false
        options.promptsUserIfNeeded = false
        options.allowsRunningApplicationSubstitution = false
        NSWorkspace.shared.open([toggle], withApplicationAt: host, configuration: options) { app, error in
            let sent = app != nil && error == nil
            DispatchQueue.main.async {
                self.finish(sent ? nil : "无法切换触控板手势。请重新打开最新版轻叩后再试。")
            }
        }
    }

    private func finish(_ message: String?) {
        if let message {
            let alert = NSAlert()
            alert.messageText = "轻叩手势"
            alert.informativeText = message
            alert.addButton(withTitle: "好")
            if #available(macOS 14, *) { NSApp.activate() }
            else { NSApp.activate(ignoringOtherApps: true) }
            alert.runModal()
        }
        NSApp.terminate(nil)
    }
}

private let helper = GestureSwitch()
let application = NSApplication.shared
application.delegate = helper
application.run()
