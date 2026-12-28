import AppKit
import ApplicationServices
import Carbon

nonisolated enum AccessStatus: Sendable, Equatable {
    case granted, needsConsent, denied, waitingForLaunch, unavailable, notInstalled
}

nonisolated enum AccessItem: String, CaseIterable, Sendable {
    case bilibili, safari, chrome, music, tv, quickTime, spotify, vlc

    var title: String {
        switch self {
        case .bilibili: "哔哩哔哩"
        case .safari: "Safari"
        case .chrome: "Chrome"
        case .music: "音乐"
        case .tv: "Apple TV"
        case .quickTime: "QuickTime Player"
        case .spotify: "Spotify"
        case .vlc: "VLC"
        }
    }

    var bundle: String {
        switch self {
        case .bilibili: "com.bilibili.bilibiliPC"
        case .safari: "com.apple.Safari"
        case .chrome: "com.google.Chrome"
        case .music: "com.apple.Music"
        case .tv: "com.apple.TV"
        case .quickTime: "com.apple.QuickTimePlayerX"
        case .spotify: "com.spotify.client"
        case .vlc: "org.videolan.vlc"
        }
    }

    private var running: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundle).filter { !$0.isTerminated }
    }

    var installed: Bool {
        if !running.isEmpty { return true }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// Call off the main thread. Only an explicit user action should pass
    /// prompt: true. Automation consent may block until the user responds.
    func inspect(prompt: Bool) -> AccessStatus {
        let event: (AEEventClass, AEEventID)
        switch self {
        case .safari: event = (code("sfri"), code("dojs"))
        case .chrome: event = (code("CrSu"), code("ExJa"))
        case .music, .tv, .quickTime, .spotify, .vlc: event = (kAECoreSuite, kAEGetData)
        case .bilibili:
            guard installed else { return .notInstalled }
            var options: [String: Any] = ["AXTrustedCheckOptionPrompt": prompt]
            if #available(macOS 27.3, *) {
                options[kAXTrustedCheckOptionTargetBundleIdentifier as String] = bundle
            }
            // AX prompts are asynchronous. A false result does not distinguish
            // an unanswered request from a previous denial. Recheck on return.
            return AXIsProcessTrustedWithOptions(options as CFDictionary) ? .granted : .needsConsent
        }

        // A PID address cannot launch an app. This preflight sends no Apple
        // event and cannot inspect the current tab or the player's contents.
        let apps = running
        guard let app = apps.first else { return installed ? .waitingForLaunch : .notInstalled }
        guard apps.count == 1 else { return .unavailable }
        guard app.isFinishedLaunching, !app.isTerminated, app.processIdentifier > 1 else {
            return .waitingForLaunch
        }
        let target = NSAppleEventDescriptor(processIdentifier: app.processIdentifier)
        guard let address = target.aeDesc else { return .unavailable }
        let status = AEDeterminePermissionToAutomateTarget(address, event.0, event.1, prompt)
        if status == noErr { return .granted }
        if status == errAEEventWouldRequireUserConsent { return .needsConsent }
        if status == errAEEventNotPermitted { return .denied }
        if status == procNotFound || app.isTerminated { return .waitingForLaunch }
        return .unavailable
    }

    private func code(_ text: String) -> OSType {
        text.utf8.reduce(0) { $0 << 8 | OSType($1) }
    }
}
