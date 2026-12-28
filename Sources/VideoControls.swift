import AppKit
import ApplicationServices

// Short-lived accessibility handles, created and used only by PlaybackService.
// No click coordinates, global keystrokes, or input monitoring.
nonisolated final class VideoControls: @unchecked Sendable {
    static let bilibili = "com.bilibili.bilibiliPC"
    static func supports(_ bundle: String) -> Bool {
        bundle == bilibili || WebVideo.supports(bundle)
    }

    static func authorized(_ bundle: String) -> Bool {
        if #available(macOS 27.3, *) {
            return AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier as String:bundle] as CFDictionary)
        }
        return AXIsProcessTrusted()
    }

    private let bundle: String
    private let pid: pid_t
    private let app: AXUIElement
    private let window: AXUIElement
    private let session: KBMediaSession?
    private let foregroundPID: pid_t
    private let windowToken: Int
    private let step: Int
    private let start = ContinuousClock.now

    private var slider: AXUIElement?
    private var media: AXUIElement?
    private var clock: AXUIElement?
    private var forward: AXUIElement?
    private var backward: AXUIElement?
    private var live = false
    private var ambiguous = false
    private var videoCount = 0

    private static func get(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func element(_ object: AXUIElement, _ name: String) -> AXUIElement? {
        guard let item = get(object, name), CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
        return (item as! AXUIElement)
    }

    // Only retain a per-process hash. A change between capture and release
    // invalidates keyboard actions even if Electron reuses the same window.
    private static func identity(_ window: AXUIElement) -> Int {
        (get(window, kAXTitleAttribute) as? String ?? "").hashValue
    }

    private init?(bundle: String, pid: pid_t, session: KBMediaSession?, step: Int) {
        guard Self.supports(bundle), pid > 1,
              let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              foreground == pid || (bundle == Self.bilibili && session?.pid == pid && session?.bundle == bundle),
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundle else { return nil }
        guard Self.authorized(bundle) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.065)
        guard let window = Self.element(app, kAXFocusedWindowAttribute),
              Self.get(window, kAXRoleAttribute) as? String == kAXWindowRole,
              Self.get(window, kAXModalAttribute) as? Bool != true,
              Self.get(window, kAXMinimizedAttribute) as? Bool != true else { return nil }
        self.app = app
        self.window = window
        self.foregroundPID = foreground
        self.pid = pid
        self.bundle = bundle
        self.step = [5,10,15].contains(step) ? step : 5
        self.session = session
        self.windowToken = Self.identity(window)
        AXUIElementSetMessagingTimeout(window, 0.065)
    }

    static func capture(bundle: String, pid: pid_t, session: KBMediaSession?, step: Int) -> PlaybackTarget? {
        guard let controls = VideoControls(bundle: bundle, pid: pid, session: session, step: step) else { return nil }
        if bundle == bilibili { controls.exposePlayer() }
        return controls.find()
    }

    // Electron 22 can expose only the native title bar until an accessibility
    // client requests the web UI. Only request it on the authorized Bili PID.
    // The setter can report notImplemented while the web area loads, so
    // wait for the actual window children instead of relying on its status.
    private func exposePlayer() {
        func hasWebArea() -> Bool {
            guard let children = Self.get(window, kAXChildrenAttribute) as? [AXUIElement] else { return false }
            return children.prefix(10).contains { Self.get($0, kAXRoleAttribute) as? String == "AXWebArea" }
        }
        guard !hasWebArea(), !Task.isCancelled else { return }
        for key in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            var settable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(app, key as CFString, &settable) == .success,
                  settable.boolValue else { continue }
            if Self.get(app, key) as? Bool != true {
                _ = AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanTrue)
            }
            let limit = ContinuousClock.now.advanced(by: .milliseconds(145))
            repeat {
                if Task.isCancelled || hasWebArea() { return }
                Thread.sleep(forTimeInterval: 0.012)
            } while ContinuousClock.now < limit
        }
    }

    // Accept time pairs like 3:15 / 21:40. Ignore percentages, volume and
    // non-seekable streams. No text from chat, search or comments is stored.
    static func timePair(_ label: String) -> (Double, Double)? {
        let halves = label.split(separator: "/", omittingEmptySubsequences: false)
        guard halves.count == 2, label.utf8.count <= 40 else { return nil }
        func parse(_ half: Substring) -> Int? {
            let parts = half.trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: ":", omittingEmptySubsequences: false)
            guard (2...3).contains(parts.count) else { return nil }
            var sum = 0
            for (index, part) in parts.enumerated() {
                guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isNumber }),
                      let value = Int(part), index == 0 || (part.count == 2 && value < 60) else { return nil }
                sum = 60 * sum + value
            }
            return sum
        }
        guard let current = parse(halves[0]), let total = parse(halves[1]), current < total else { return nil }
        return (Double(current), Double(total))
    }

    private static func label(_ item: AXUIElement) -> String {
        [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute].compactMap {
            get(item, $0) as? String
        }.joined(separator: " ").lowercased()
    }

    static func timelineLabel(_ text: String) -> Bool {
        let name = text.lowercased()
        guard !["音量","volume","speed","倍速","亮度","brightness"].contains(where: name.contains) else { return false }
        return ["进度", "播放位置", "播放时间", "时间轴", "seek", "time scrubber",
                "timeline", "playback position", "video progress", "media time"].contains(where: name.contains)
    }

    private func readSlider(_ item: AXUIElement) -> (time: Double, total: Double, scale: Double)? {
        guard let value = Self.get(item, kAXValueAttribute) as? Double, value.isFinite,
              let max = Self.get(item, kAXMaxValueAttribute) as? Double, max.isFinite, max > 0,
              let min = Self.get(item, kAXMinValueAttribute) as? Double, min == 0,
              value >= 0, value < max, Self.timelineLabel(Self.label(item)) else { return nil }
        let valueText = Self.get(item, kAXValueDescriptionAttribute) as? String ?? ""
        if let (now, total) = Self.timePair(valueText), abs(value / max * total - now) < 2 {
            return (now, total, max / total)
        }
        guard max > 1, max != 100, !valueText.contains("%") else { return nil }
        return (value, max, 1)
    }

    private func readClock(_ item: AXUIElement) -> (Double,Double)? {
        // Only read accessible time controls in the desktop player. Some
        // Electron versions expose the elapsed and duration as sibling spans.
        for attribute in [kAXValueAttribute, kAXDescriptionAttribute] {
            if let text = Self.get(item, attribute) as? String, let pair = Self.timePair(text) { return pair }
        }
        guard let children = Self.get(item, kAXChildrenAttribute) as? [AXUIElement],
              (1...5).contains(children.count) else { return nil }
        return Self.clockParts(children.compactMap { Self.get($0, kAXValueAttribute) as? String })
    }

    static func clockParts(_ parts: [String]) -> (Double,Double)? {
        if let pair = timePair(parts.joined()) { return pair }
        let times = parts.filter { $0.contains(":") }
        guard times.count == 2 else { return nil }
        return timePair(times.joined(separator: "/"))
    }

    private func find() -> PlaybackTarget? {
        // Stay within a single player window. In Bilibili skip the comment
        // overlay, recommendations and other subtrees before the time label.
        var pending = [window]
        var remaining = 360
        let attrs = [kAXRoleAttribute, kAXSubroleAttribute, "AXDOMClassList",
                     "AXDOMIdentifier", kAXChildrenAttribute] as CFArray
        while let item = pending.popLast(), remaining > 0,
              start.duration(to: .now) < .milliseconds(510) {
            guard !Task.isCancelled else { return nil }
            remaining -= 1
            AXUIElementSetMessagingTimeout(item, 0.055)
            var result: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(item, attrs, [], &result) == .success,
                  let fields = result as? [Any], fields.count == 5, let role = fields[0] as? String else { continue }
            let subrole = fields[1] as? String ?? ""
            let classes = (fields[2] as? [String] ?? []).joined(separator:" ") + " " + (fields[3] as? String ?? "")
            if bundle == Self.bilibili {
                if classes.contains("dm-wrap") || classes.contains("dm-mask-wrap") ||
                   classes.contains("bili-video-card") || classes.contains("app_home--") { continue }
                if classes.contains("bpx-player-ctrl-time-label"), session != nil, readClock(item) != nil {
                    clock = item
                    break
                }
            }
            if role == "AXVideo" || subrole == "AXVideo" || subrole == "AXHTMLVideo" {
                videoCount += 1
                media = item
            } else if media == nil && (classes.contains("bpx-player") || classes.contains("bilibili-player")) {
                media = item
            }
            if bundle == Self.bilibili, classes.contains("player-ctrl-time"), readClock(item) != nil {
                clock = item
            }
            if role == kAXSliderRole, readSlider(item) != nil {
                if slider != nil { ambiguous = true }
                else { slider = item }
            } else if role == kAXButtonRole {
                let name = Self.label(item)
                if name.contains("返回直播") || name.contains("go live") { live = true }
                if name.contains("15 秒") || name.contains("15秒") || name.contains("15 seconds") {
                    if ["快进","前进","forward"].contains(where: name.contains) { forward = item }
                    if ["快退","后退","back","rewind"].contains(where: name.contains) { backward = item }
                }
            }
            if [kAXTextFieldRole,kAXTextAreaRole,kAXMenuRole,kAXToolbarRole,kAXTableRole,
                kAXListRole,kAXStaticTextRole,"AXLink"].contains(role) { continue }
            if let children = fields[4] as? [AXUIElement] {
                pending.append(contentsOf: children.prefix(80).reversed())
            }
        }
        guard !ambiguous, videoCount <= 1, !live, current() else { return nil }
        if bundle == Self.bilibili, let clock, session != nil, let pair = readClock(clock) {
            let state = ScriptMediaState(elapsed: pair.0, duration: pair.1, id: "player-clock")
            return PlaybackTarget(timeline: state, failure: "播放窗口或进度已改变，请重新滑动") { [self] seconds in
                guard current(), let clock = self.clock, attached(clock), let now = readClock(clock),
                      now.1 == state.duration,
                      abs(now.0 - state.elapsed) <= 3 + 3 * Double(start.duration(to: .now).components.seconds)
                else { return .failed }
                return jump(from: state, seconds: seconds)
            }
        }
        guard foregroundPID == pid else { return nil }
        if let slider, let time = readSlider(slider) {
            var writable = DarwinBoolean(false)
            AXUIElementIsAttributeSettable(slider, kAXValueAttribute as CFString, &writable)
            if writable.boolValue || session != nil {
                let state = ScriptMediaState(elapsed: time.time, duration: time.total, id: "visible-video")
                let settable = writable.boolValue
                return PlaybackTarget(timeline: state) { [self] seconds in
                    moveSlider(from: state, by: seconds, writable: settable)
                }
            }
        }
        // Bilibili alone gets a PID-directed arrow shortcut. Do not post
        // keys to a browser, a background app, a menu or a text editor.
        if bundle == Self.bilibili, keyTarget() {
            return PlaybackTarget(timeline: nil, mode: .keys(step)) { [self] seconds in
                sendArrows(seconds)
            }
        }
        if forward != nil && backward != nil {
            return PlaybackTarget(timeline: nil, mode: .fixed15) { [self] seconds in
                guard current(), let button = seconds > 0 ? forward : backward, attached(button) else { return .failed }
                return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success ? .fixed15 : .failed
            }
        }
        return nil
    }

    private func attached(_ element: AXUIElement) -> Bool {
        guard let parent = Self.element(element, kAXWindowAttribute) else { return false }
        return CFEqual(window, parent)
    }

    private func current() -> Bool {
        guard !Task.isCancelled, start.duration(to: .now) < .seconds(12),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == foregroundPID,
              let current = Self.element(app, kAXFocusedWindowAttribute), CFEqual(current, window),
              Self.identity(window) == windowToken, session?.isCurrent() != false,
              AudioActivity.isPlaying(pid: pid, bundle: bundle) else { return false }
        return true
    }

    private func moveSlider(from track: ScriptMediaState, by seconds: Double, writable: Bool) -> SeekResult {
        guard current(), let slider, attached(slider), let now = readSlider(slider),
              abs(now.total - track.duration) < 0.5,
              abs(now.time - track.elapsed) <= 2 + 3 * Double(start.duration(to: .now).components.seconds) else { return .failed }
        let goal = min(now.total, max(0, track.elapsed + seconds))
        if writable {
            let status = AXUIElementSetAttributeValue(slider, kAXValueAttribute as CFString,
                                                      NSNumber(value: goal * now.scale))
            if status == .success { return .sent }
            guard status == .attributeUnsupported || status == .notImplemented else { return .failed }
        }
        return jump(from: track, seconds: seconds)
    }

    private func jump(from track: ScriptMediaState, seconds: Double) -> SeekResult {
        let goal = min(track.duration, max(0, track.elapsed + seconds))
        if let session, current() {
            switch session.jump(to: goal) {
            case .accepted: return .sent
            case .rejected: break
            default: return .failed
            }
        }
        if bundle == Self.bilibili && keyTarget() {
            return sendArrows(SeekMode.keys(step).amount(seconds))
        }
        if let session {
            return PlaybackTarget.skip(seconds, allowFixed: true) { current() ? session.skip(by: $0) : .uncertain }
        }
        return .failed
    }

    static func safeFocus(_ role: String, editable: Bool) -> Bool {
        !editable && ["AXWebArea", "AXGroup", "AXVideo", "AXScrollArea",
                      "AXWindow", "AXStaticText", "AXImage"].contains(role)
    }

    private func keyTarget() -> Bool {
        guard bundle == Self.bilibili, foregroundPID == pid, current(), CGPreflightPostEventAccess(),
              CGEventSource.flagsState(.combinedSessionState).intersection(
                  [.maskCommand,.maskAlternate,.maskControl,.maskShift,.maskSecondaryFn]).isEmpty,
              let focus = Self.element(app, kAXFocusedUIElementAttribute),
              let role = Self.get(focus, kAXRoleAttribute) as? String,
              Self.safeFocus(role, editable: Self.get(focus, "AXEditable") as? Bool == true),
              CFEqual(focus,window) || attached(focus) else { return false }
        if let media, attached(media) { return true }
        // A Chromium app may omit the video node. Require both its system
        // media session and a distinct video window, never the generic home UI.
        let name = (Self.get(window, kAXTitleAttribute) as? String ?? "").lowercased()
        guard session != nil, name.count > 2, !name.contains("直播"),
              !["哔哩哔哩", "哔哩哔哩客户端", "bilibili", "bilibili - 哔哩哔哩"].contains(name),
              role == "AXWebArea" || role == "AXGroup" else { return false }
        return true
    }

    private func sendArrows(_ seconds: Double) -> SeekResult {
        let count = Int(abs(seconds) / Double(step))
        guard (1...24).contains(count) else { return .failed }
        let key: CGKeyCode = seconds > 0 ? 124 : 123
        for index in 0..<count {
            if index > 0 { Thread.sleep(forTimeInterval: 0.042) }
            guard keyTarget(), let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else { return .failed }
            down.flags = []; up.flags = []
            down.postToPid(pid)
            up.postToPid(pid)
        }
        return .sent
    }
}
