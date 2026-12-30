import AppKit
import ServiceManagement

@MainActor protocol ActionPerforming: AnyObject {
    var accessibilityGranted: Bool { get }
    func requestAccessibility()
    func adjustBrightness(by delta: Double) -> Result<Double, ActionError>
    func adjustVolume(by delta: Double) -> Result<Double, ActionError>
    func adjustKeyboardBrightness(by delta: Double) -> Result<Double, ActionError>
    func prepareClose()
    func cancelClose()
    func closeFrontWindow() -> Result<Void, ActionError>
}

extension SystemActions: ActionPerforming {}

enum Feedback: Equatable {
    case brightness(Double), volume(Double), keyboard(Double), closed, gestureState(Bool), issue(String)
    case playback(elapsed: Double, duration: Double), skip(Double)
}

enum Connection: Equatable {
    case starting, active, paused, failed(String)
    var label: String {
        switch self {
        case .starting: "连接中"
        case .active: "运行中"
        case .paused: "已暂停"
        case .failed: "未连接"
        }
    }
}

extension GestureSettings {
    static func load(_ prefs: UserDefaults) -> Self {
        var s = Self()
        guard let p = prefs.dictionary(forKey: "gestures") else { return s }
        s.brightnessEnabled = p["brightness"] as? Bool ?? true
        s.volumeEnabled = p["volume"] as? Bool ?? true
        s.keyboardEnabled = p["keyboard"] as? Bool ?? true
        s.seekEnabled = p["seek"] as? Bool ?? true
        s.closeEnabled = p["close"] as? Bool ?? true
        func number(_ key: String, _ initial: Double, _ range: ClosedRange<Double>) -> Double {
            guard let n = p[key] as? Double, n.isFinite else { return initial }
            return min(max(n, range.lowerBound),range.upperBound)
        }
        s.edgeWidth = number("width", s.edgeWidth, 0.04...0.15)
        s.sensitivity = number("sensitivity", s.sensitivity, 0.5...2)
        s.closePressure = number("pressure", s.closePressure, 180...500)
        return s
    }
    func store(_ prefs: UserDefaults) {
        prefs.set(["brightness":brightnessEnabled, "volume":volumeEnabled, "keyboard":keyboardEnabled, "close":closeEnabled,
                   "seek":seekEnabled, "sensitivity":sensitivity, "width":edgeWidth, "pressure":closePressure] as [String: Any],
                  forKey: "gestures")
    }
}

@MainActor
final class Hub: ObservableObject {
    @Published var settings: GestureSettings {
        didSet {
            guard oldValue != settings else { return }
            settings.store(defaults)
            clearGesture()
        }
    }
    @Published var feedbackEnabled: Bool {
        didSet { defaults.set(!feedbackEnabled, forKey: "hideFeedback") }
    }
    @Published var hapticsEnabled: Bool {
        didSet {
            guard oldValue != hapticsEnabled else { return }
            defaults.set(hapticsEnabled, forKey: "hapticsEnabled")
            haptics.finish()
        }
    }
    @Published var biliStep: Int {
        didSet {
            guard oldValue != biliStep else { return }
            defaults.set(biliStep, forKey: "biliStep")
            clearGesture()
        }
    }
    @Published var showMenuBarIcon: Bool {
        didSet {
            guard oldValue != showMenuBarIcon else { return }
            defaults.set(!showMenuBarIcon, forKey: "hideMenuBarIcon")
            onIconChanged?(showMenuBarIcon)
        }
    }
    @Published var strength: HapticStrength {
        didSet {
            guard oldValue != strength else { return }
            defaults.set(strength.rawValue, forKey: "hapticStrength")
        }
    }
    var supportsHapticStrength: Bool { pad.supportsHapticStrength }
    func selectStrength(_ newValue: HapticStrength) {
        guard strength != newValue else { return }
        strength = newValue
        guard hapticsEnabled, state == .active, supportsHapticStrength else { return }
        if let onHaptic { onHaptic(newValue) }
        else { pad.playHaptic(newValue) }
    }
    @Published private(set) var state: Connection = .starting {
        didSet { if oldValue != state { onState?(state) } }
    }
    @Published private(set) var hasPermission = false
    @Published private(set) var login: SMAppService.Status = .notRegistered
    @Published private(set) var practicing = false
    @Published private(set) var contact: PadFrame?
    @Published private(set) var practiceResult: Feedback?
    @Published private(set) var peak = 0
    @Published private(set) var demoBrightness = 0.5
    @Published private(set) var demoVolume = 0.5
    @Published private(set) var demoKeyboard = 0.5
    let demoDuration = 180.0
    @Published private(set) var demoElapsed = 90.0
    var onState: ((Connection) -> Void)?
    var onPractice: ((Bool) -> Void)?
    var onFeedback: ((Feedback) -> Void)?
    var onLevel: ((Feedback) -> Void)?
    var onHaptic: ((HapticStrength) -> Void)?
    var onGesturesEnabledChanged: ((Bool) -> Void)?
    var onIconChanged: ((Bool) -> Void)?
    var dismiss: (() -> Void)?
    let permissions: PermissionCenter
    private let defaults: UserDefaults
    private let actions: any ActionPerforming
    private let playback: any PlaybackControlling
    private var seekTask: Task<Void, Never>?
    private var target: PlaybackTarget?
    var practiceJump: Int { Int((demoElapsed - practiceStart).rounded()) }
    private var practiceStart = 90.0
    private var travel = 0.0
    private var previewOffset = 0.0
    private var startedSeek = 0.0
    private let pad = Touchpad()
    private var engine = GestureEngine()
    private var haptics = HapticSteps()
    private var timer: Timer?
    private var sleeping = false
    private var paused = false
    var gesturesEnabled: Bool { !paused }
    private var panelVisible = false
    private var waitForLift = false
    private var touching = false
    private var slideMuted = false
    private var queued: GestureAction?
    private var scheduled: Task<Void, Never>?
    private var lastUpdate = 0.0
    private var lastDraw = 0.0
    private var lastAlert = 0.0
    private var retryAt = 0.0
    private var uptime: Double { ProcessInfo.processInfo.systemUptime }

    init(actions: any ActionPerforming = SystemActions(), defaults: UserDefaults = .standard,
         playback: any PlaybackControlling = PlaybackService(), permissions: PermissionCenter? = nil) {
        self.permissions = permissions ?? PermissionCenter(defaults: defaults)
        self.actions = actions
        self.playback = playback
        self.defaults = defaults
        let step = defaults.integer(forKey: "biliStep")
        biliStep = [5, 10, 15].contains(step) ? step : 5
        settings = .load(defaults)
        showMenuBarIcon = !defaults.bool(forKey: "hideMenuBarIcon")
        feedbackEnabled = !defaults.bool(forKey: "hideFeedback")
        hapticsEnabled = defaults.object(forKey: "hapticsEnabled") as? Bool ?? true
        strength = (defaults.object(forKey: "hapticStrength") as? Int)
            .flatMap(HapticStrength.init(rawValue:)) ?? .medium
        paused = defaults.bool(forKey: "paused")
        #if !SIMULATED_MENU_INPUT
        pad.onFrame = { [weak self] frame in
            self?.receive(frame, dragging: NSEvent.pressedMouseButtons != 0)
        }
        #endif
    }

    func start() {
        stop()
        if paused { state = .paused; return }
        if sleeping { state = .starting; return }
        connect()
        let timer = Timer(timeInterval: 2, target: self, selector: #selector(poll),
                          userInfo: nil, repeats: true)
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        leavePractice()
        pad.disconnect()
        touching = false
        waitForLift = false
        clearGesture()
        state = .starting
    }

    private func connect() {
        clearGesture()
        if let reason = pad.connect() {
            state = .failed(reason)
            retryAt = uptime + 8
        } else {
            state = .active
        }
    }

    func setSleeping(_ value: Bool) {
        guard sleeping != value else { return }
        sleeping = value
        start()
    }

    func togglePause() {
        setGesturesEnabled(!gesturesEnabled)
    }

    func setGesturesEnabled(_ enabled: Bool) {
        guard enabled != gesturesEnabled else { return }
        paused = !enabled
        defaults.set(paused, forKey: "paused")
        // A cold-launch URL can arrive before the app has started monitoring.
        if state != .starting || timer != nil { start() }
        onGesturesEnabledChanged?(enabled)
    }

    func readLevel(_ metric: Gauge.Metric) -> Double? {
        switch metric {
        case .light: try? actions.adjustBrightness(by: 0).get()
        case .sound: try? actions.adjustVolume(by: 0).get()
        case .keyboard: try? actions.adjustKeyboardBrightness(by: 0).get()
        }
    }

    func showPanel() {
        panelVisible = true
        clearGesture()
        updatePermission()
        permissions.refreshPendingBili()
        login = SMAppService.mainApp.status
    }

    func hidePanel() {
        leavePractice()
        clearGesture()
        panelVisible = false
    }

    func changePractice() {
        if practicing { leavePractice(); return }
        guard state == .active else { return }
        clearGesture()
        practiceResult = nil
        peak = 0
        demoBrightness = 0.5
        demoVolume = 0.5
        demoKeyboard = 0.5
        demoElapsed = demoDuration / 2
        practicing = true
        onPractice?(true)
    }

    private func leavePractice() {
        guard practicing else { return }
        practicing = false
        contact = nil
        practiceResult = nil
        clearGesture()
        onPractice?(false)
    }

    func requestPermission() {
        dismiss?()
        if #available(macOS 27.3, *), !actions.accessibilityGranted {
            let sheet = NSAlert()
            sheet.messageText = "选择允许轻叩控制的应用"
            sheet.informativeText = "在“隐私与安全”里的“系统与 App 保护覆盖”中，点“＋”添加“轻叩”。如需使用视频快捷键，请选择“哔哩哔哩”。如需重按关窗，请选择相应的应用。\n\n无需授予完全控制权限。调节亮度和音量无需这项授权。"
            sheet.addButton(withTitle: "打开系统设置")
            sheet.addButton(withTitle: "取消")
            guard sheet.runModal() == .alertFirstButtonReturn else { return }
        }
        actions.requestAccessibility()
    }

    func updatePermission() {
        let granted = actions.accessibilityGranted
        if hasPermission != granted {
            hasPermission = granted
            if granted { permissions.refreshPendingBili() }
        }
    }

    func toggleLogin() {
        let item = SMAppService.mainApp
        do {
            switch item.status {
            case .enabled: try item.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default:
                try item.register()
                if item.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            onFeedback?(.issue("请将轻叩移到“应用程序”后重试"))
        }
        login = item.status
    }

    func enableLoginIfNeeded() throws {
        let service = SMAppService.mainApp
        defer { login = service.status }
        if service.status != .enabled && service.status != .requiresApproval {
            try service.register()
        }
    }

    @objc private func poll() {
        if panelVisible { updatePermission() }
        if case .failed = state {
            if uptime >= retryAt { connect() }
        } else if state == .active && !pad.running {
            leavePractice()
            pad.disconnect()
            clearGesture()
            touching = false
            waitForLift = false
            state = .failed("触控板连接中断，正在重试")
            retryAt = uptime + 0.8
        }
    }

    private func clearGesture() {
        cancelSeek()
        scheduled?.cancel()
        scheduled = nil
        queued = nil
        waitForLift = touching
        actions.cancelClose()
        engine.reset()
        haptics.finish()
        slideMuted = false
    }

    func receive(_ frame: PadFrame, dragging: Bool = false) {
        guard state == .active, !paused, !sleeping else { return }
        let first = !touching && frame.count != 0
        if first { cancelSeek() }
        touching = frame.count != 0
        if waitForLift {
            if !touching { waitForLift = false }
            return
        }
        let pair = frame.isPair
        if touching && !frame.isFinger && !pair {
            contact = nil
            clearGesture()
            return
        }
        let wasPair = engine.trackingPair
        if wasPair && frame.isFinger {
            // The first lift ends a keyboard stroke. Apply its final valid
            // motion, then wait for both fingers to lift before rearming.
            flush()
            contact = nil
            clearGesture()
            return
        }
        let wasSeeking = engine.seeking
        let action = engine.process(frame, settings: settings, dragging: dragging)
        if pair {
            guard engine.trackingPair else {
                // An ordinary two-finger scroll must discard any pending
                // single-finger adjustment or uncommitted media jump.
                contact = nil
                clearGesture()
                return
            }
            if !wasPair { actions.cancelClose() }
        }
        if practicing {
            if first { practiceResult = nil; peak = 0; practiceStart = demoElapsed }
            if touching {
                if uptime - lastDraw > 0.025 || first || pair != wasPair {
                    contact = frame
                    lastDraw = uptime
                }
                if !pair && Int(frame.pressure) > peak { peak = Int(frame.pressure) }
            } else if contact != nil {
                contact = nil
            }
        }
        if first, frame.isFinger, !practicing, !panelVisible, settings.closeEnabled,
           frame.x >= 1 - GestureEngine.cornerWidth, frame.y >= 1 - GestureEngine.cornerHeight {
            actions.prepareClose()
        }
        if wasSeeking && !engine.seeking && (touching || dragging) { cancelSeek() }
        if !touching {
            if wasSeeking && target != nil { finishSeek() }
            flush()
            haptics.finish()
            actions.cancelClose()
            slideMuted = false
            return
        }
        guard let action else { return }
        if practicing {
            switch action {
            case .brightness(let delta):
                let previous = demoBrightness
                demoBrightness = min(1, max(0, demoBrightness + delta))
                practiceResult = .brightness(demoBrightness)
                tick(to: demoBrightness, from: previous)
            case .volume(let delta):
                let previous = demoVolume
                demoVolume = min(1, max(0, demoVolume + delta))
                practiceResult = .volume(demoVolume)
                tick(to: demoVolume, from: previous)
            case .keyboard(let delta):
                let previous = demoKeyboard
                demoKeyboard = min(1, max(0, demoKeyboard + delta))
                practiceResult = .keyboard(demoKeyboard)
                tick(to: demoKeyboard, from: previous)
            case .seek(let delta):
                let previous = demoElapsed
                travel += 60 * delta
                demoElapsed = min(demoDuration, max(0, practiceStart + SeekMode.seconds.amount(travel)))
                practiceResult = .playback(elapsed: demoElapsed, duration: demoDuration)
                tick(to: demoElapsed / demoDuration, from: previous / demoDuration, spacing: 5 / demoDuration)
            case .close:
                practiceResult = .closed
            }
            return
        }
        if case .seek(let delta) = action {
            if !panelVisible { scrub(delta) }
        } else if action == .close {
            guard !panelVisible else { return }
            switch actions.closeFrontWindow() {
            case .success:
                onLevel?(.closed)
                if feedbackEnabled { onFeedback?(.closed) }
            case .failure(let reason):
                updatePermission()
                alert(reason.localizedDescription)
            }
            actions.cancelClose()
        } else if !slideMuted {
            accumulate(action)
        }
    }

    private func cancelSeek() {
        seekTask?.cancel()
        seekTask = nil
        target = nil
        travel = 0
        previewOffset = 0
    }

    // One player lookup per stroke. Keep collecting deltas while that
    // lookup is in flight, including the last frame of a short swipe.
    private func scrub(_ delta: Double) {
        // Only clip the preview, so a fast stroke past the limit can unwind exactly.
        travel += 60 * delta
        if seekTask == nil {
            startedSeek = uptime
            seekTask = Task { [weak self, playback, biliStep] in
                guard !Task.isCancelled, let player = await playback.capture(biliStep: biliStep),
                      !Task.isCancelled, let self, uptime - startedSeek < 0.65 else { return }
                target = player
                previewSeek()
                if !touching { finishSeek() }
            }
        } else {
            previewSeek()
        }
    }

    private func previewSeek() {
        guard let target else { return }
        let seconds = target.bounded(travel)
        guard seconds != previewOffset else { return }
        tick(to: (seconds + 120) / 240, from: (previewOffset + 120) / 240, spacing: 5.0 / 240)
        previewOffset = seconds
        guard feedbackEnabled else { return }
        if let time = target.timeline {
            onFeedback?(.playback(elapsed: time.elapsed + seconds, duration: time.duration))
        } else {
            onFeedback?(.skip(seconds))
        }
    }

    private func finishSeek() {
        guard let player = target, previewOffset != 0, uptime - startedSeek < 12 else {
            cancelSeek()
            return
        }
        let seconds = previewOffset
        target = nil
        seekTask = Task { [weak self, playback] in
            guard !Task.isCancelled else { return }
            let moved = await playback.commit(player, offset: seconds)
            guard !Task.isCancelled, let self else { return }
            if feedbackEnabled {
                if moved == .failed { alert(player.failure) }
                if moved == .fixed15 { onFeedback?(.skip(SeekMode.fixed15.amount(seconds))) }
            }
            cancelSeek()
        }
    }

    private func tick(to level: Double, from initial: Double?, spacing: Double = 0.05) {
        guard hapticsEnabled, touching,
              haptics.shouldTick(to: level, from: initial, at: uptime, spacing: spacing) else { return }
        if let onHaptic { onHaptic(strength) }
        else { pad.playHaptic(strength) }
    }

    private func adjust(_ delta: Double, using update: (Double) -> Result<Double, ActionError>)
        -> Result<Double, ActionError> {
        // A zero delta is a read-only level query. Sample once per gesture
        // so pushing past a limit never creates a spurious initial tick.
        let read = touching && hapticsEnabled && haptics.needsBaseline && delta != 0
        let initial = read ? try? update(0).get() : nil
        let result = update(delta)
        if delta != 0, case .success(let level) = result {
            tick(to: level, from: initial)
        }
        return result
    }

    // Merge frame deltas instead of losing travel when the device reports
    // faster than the screen or audio service can update. Flush on lift.
    private func accumulate(_ action: GestureAction) {
        switch (queued, action) {
        case (.brightness(let a), .brightness(let b)): queued = .brightness(a+b)
        case (.volume(let a), .volume(let b)): queued = .volume(a+b)
        case (.keyboard(let a), .keyboard(let b)): queued = .keyboard(a+b)
        default: queued = action
        }
        let remaining = 1.0/30 - (uptime - lastUpdate)
        if remaining <= 0 { flush(); return }
        if scheduled == nil {
            scheduled = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.flush()
            }
        }
    }

    private func flush() {
        scheduled?.cancel()
        scheduled = nil
        guard let action = queued else { return }
        queued = nil
        guard state == .active, !practicing, !slideMuted else { return }
        lastUpdate = uptime
        let outcome: Result<Feedback, ActionError>
        switch action {
        case .brightness(let delta):
            outcome = adjust(delta, using: actions.adjustBrightness(by:)).map(Feedback.brightness)
        case .volume(let delta):
            outcome = adjust(delta, using: actions.adjustVolume(by:)).map(Feedback.volume)
        case .keyboard(let delta):
            outcome = adjust(delta, using: actions.adjustKeyboardBrightness(by:)).map(Feedback.keyboard)
        case .close, .seek:
            return
        }
        switch outcome {
        case .success(let result):
            onLevel?(result)
            if feedbackEnabled { onFeedback?(result) }
        case .failure(let error):
            slideMuted = true
            alert(error.localizedDescription)
        }
    }

    private func alert(_ message: String) {
        guard uptime - lastAlert > 1.5 else { return }
        lastAlert = uptime
        onFeedback?(.issue(message))
    }
}
