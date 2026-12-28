import notify
import AppIntents
import Foundation
import WidgetKit
#if WIDGET_TARGET
import AppKit
#endif

// The main app is the only owner of the preference. Publish a one-bit
// presentation value to the widget, never a path, gesture or command.
enum GestureIndicator {
    // Stable since 1.2 so existing Control Center placements survive the
    // change in function. The IPC namespace is new to isolate old clients.
    static let kind = "local.knockbar.EdgeGestures.SlideFeedback"
    static var name: String { "user.uid.\(getuid()).local.knockbar.EdgeGestures.master" }
    static func requestName(_ value: Bool) -> String { name + (value ? ".on" : ".off") }
    static func read() -> Bool? {
        var token: Int32 = -1
        guard notify_register_check(name, &token) == NOTIFY_STATUS_OK else { return nil }
        defer { notify_cancel(token) }
        var state: UInt64 = 0
        guard notify_get_state(token,&state) == NOTIFY_STATUS_OK else { return nil }
        return state == 2 ? true : state == 1 ? false : nil
    }
}

#if !WIDGET_TARGET
@MainActor enum GestureControlHost {
    private static var token: Int32 = -1
    private static var listeners: [Int32] = []
    static var apply: ((Bool) -> Void)?

    @available(macOS 27, *)
    nonisolated static func isPinned() async -> Bool {
        let controls = try? await ControlCenter.shared.currentControls()
        return controls?.contains { $0.kind == GestureIndicator.kind } == true
    }

    static func listen(_ update: @escaping (Bool) -> Void) {
        apply = update
        guard listeners.isEmpty else { return }
        for value in [false,true] {
            var receiver: Int32 = -1
            let status = notify_register_dispatch(GestureIndicator.requestName(value), &receiver, .main) { _ in
                MainActor.assumeIsolated { apply?(value) }
            }
            if status == NOTIFY_STATUS_OK { listeners.append(receiver) }
        }
    }

    static func publish(_ enabled: Bool) {
        if token < 0 {
            guard notify_register_check(GestureIndicator.name,&token) == NOTIFY_STATUS_OK else { return }
        }
        notify_set_state(token, enabled ? 2 : 1)
        if #available(macOS 27, *) {
            ControlCenter.shared.reloadControls(ofKind: GestureIndicator.kind)
        }
    }

    static func stop() {
        apply = nil
        for receiver in listeners { notify_cancel(receiver) }
        listeners.removeAll()
        if token >= 0 {
            notify_set_state(token,0)
            notify_cancel(token)
            token = -1
            if #available(macOS 27, *) { ControlCenter.shared.reloadControls(ofKind: GestureIndicator.kind) }
        }
    }
}
#endif

// Run inside the widget. An AppKit status item may already be running
// without registering an App Intents execution service with linkd.
@available(macOS 27.0, *)
struct ApplyGestureState: SetValueIntent {
    static let title: LocalizedStringResource = "设置轻叩触控板手势"
    static var allowedExecutionTargets: IntentExecutionTargets { .widgetKitExtension }
    static var supportedModes: IntentModes { .background }

    @Parameter(title: "触控板手势")
    var value: Bool

    @MainActor
    func perform() async throws -> some IntentResult {
        #if WIDGET_TARGET
        if GestureIndicator.read() == value { return .result() }
        // A same-user notification carries exactly one bit. Confirm it in
        // the main application's published state before reporting success.
        if GestureIndicator.read() != nil,
           notify_post(GestureIndicator.requestName(value)) == NOTIFY_STATUS_OK {
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(15))
                if GestureIndicator.read() == value { return .result() }
            }
        }
        // Cold launch / delayed listener. A repeated set is idempotent.
        let url = URL(string: value ? "knockbar-gestures://on" : "knockbar-gestures://off")!
        let host = Bundle.main.bundleURL.deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let options = NSWorkspace.OpenConfiguration()
        options.activates = false
        options.addsToRecentItems = false
        options.promptsUserIfNeeded = false
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: host, configuration: options)
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(40))
            if GestureIndicator.read() == value { return .result() }
        }
        throw CocoaError(.xpcConnectionInterrupted)
        #else
        if let apply = GestureControlHost.apply {
            apply(value)
        } else {
            UserDefaults.standard.set(!value, forKey:"paused")
            GestureControlHost.publish(value)
        }
        return .result()
        #endif
    }
}
