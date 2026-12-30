import AppKit
import SwiftUI
import ServiceManagement
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSPopoverDelegate {
    let hub: Hub
    let popover = NSPopover()
    let overlay = Overlay()
    private(set) var status: NSStatusItem!
    let menu = NSMenu(title: "轻叩")
    let gauge = Gauge()
    private let gestures = NSMenu(title: "触控板手势")
    private var items = [String:NSMenuItem]()
    private var hasLaunched = false
    private var openedFromControl = false
    private var menuRequested = false
    private let log = Logger(subsystem: "local.knockbar.EdgeGestures", category: "configuration")
    private var menuTracking = false
    private let presentOnStart: Bool
    private var metric = Gauge.Metric.light
    private var value: Double?

    init(hub: Hub = Hub(), presentOnStart: Bool = true) {
        self.hub = hub
        self.presentOnStart = presentOnStart
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let options = presentOnStart ? CommandLine.arguments : []
        let setup = options.contains("--hide-menu-bar") || options.contains("--enable-login")
        if options.contains("--hide-menu-bar") { hub.showMenuBarIcon = false }
        if options.contains("--enable-login") {
            do { try hub.enableLoginIfNeeded() }
            catch { log.error("Login registration: \(error.localizedDescription, privacy:.public)") }
        }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.isVisible = hub.showMenuBarIcon
        guard let button = status.button else { NSApp.terminate(nil); return }
        button.setAccessibilityIdentifier("KnockBarStatus")
        button.target = self
        button.action = #selector(dismissPanel)
        configureMenu()
        hub.onIconChanged = { [weak self] visible in
            self?.items["icon"]?.state = visible ? .on : .off
            // The status item anchors the settings popover until it closes.
            self?.restoreIconVisibility()
        }
        popover.delegate = self
        hub.onState = { [weak self] state in self?.showState(state) }
        hub.onPractice = { [weak self] practicing in
            guard let self else { return }
            if !practicing && self.popover.isShown { self.dismissPanel() }
        }
        hub.onLevel = { [weak self] level in self?.showLevel(level) }
        hub.onFeedback = { [weak self] result in
            if self?.menuTracking == true {
                if case .issue = result { self?.overlay.show(result) }
            } else { self?.overlay.show(result) }
        }
        hub.dismiss = { [weak self] in self?.dismissPanel() }
        showState(hub.state)
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(sleep), name: name, object: nil)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(wake), name: name, object: nil)
        }
        if presentOnStart {
            center.addObserver(self, selector: #selector(checkNewPlayer(_:)),
                               name: NSWorkspace.didLaunchApplicationNotification, object: nil)
            center.addObserver(self, selector: #selector(checkNewPlayer(_:)),
                               name: NSWorkspace.didActivateApplicationNotification, object: nil)
            hub.permissions.start()
            GestureControlHost.listen { [weak hub] value in hub?.setGesturesEnabled(value) }
            hub.onGesturesEnabledChanged = { value in GestureControlHost.publish(value) }
            GestureControlHost.publish(hub.gesturesEnabled)
        }
        hub.start()
        hasLaunched = true
        let event = NSAppleEventManager.shared().currentAppleEvent
        let loginLaunch = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem) ||
            event?.paramDescriptor(forKeyword: AEKeyword(keyAELaunchedAsLogInItem)) != nil
        if presentOnStart {
            log.notice("Launch loginStatus=\(SMAppService.mainApp.status.rawValue, privacy:.public) iconVisible=\(self.status.isVisible, privacy:.public) gesturesEnabled=\(self.hub.gesturesEnabled, privacy:.public)")
        }
        // Optional post-update check: no prompts, browser commands, or page reads.
        if options.contains("--check-video-access") {
            Task.detached(priority: .utility) { [log] in
                let bili = VideoControls.authorized(VideoControls.bilibili)
                let safari = String(describing: AccessItem.safari.inspect(prompt: false))
                log.notice("Video access Bilibili=\(bili, privacy:.public) Safari=\(safari, privacy:.public)")
            }
        }
        if options.contains("--request-bilibili") {
            hub.permissions.request(.bilibili)
        }
        if presentOnStart && !setup && !loginLaunch && !openedFromControl &&
            (!hub.showMenuBarIcon || !UserDefaults.standard.bool(forKey: "openedPanel")) {
            UserDefaults.standard.set(true, forKey:"openedPanel")
            openMenu()
        }
    }

    @objc private func checkNewPlayer(_ notification: Notification) {
        guard hub.permissions.enabled,
              let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let bundle = app.bundleIdentifier, AccessItem.allCases.contains(where: { $0.bundle == bundle })
        else { return }
        Task { [weak hub] in
            try? await Task.sleep(for: .milliseconds(550))
            hub?.permissions.activated(bundle)
        }
    }

    // Accept only the master switch. An obsolete feedback control cannot
    // change gesture state. No URL invokes a gesture or changes permissions.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.count == 1 else { return }
        let setting: Bool
        switch urls[0].absoluteString {
        case "knockbar-gestures://toggle": setting = !hub.gesturesEnabled
        case "knockbar-gestures://on": setting = true
        case "knockbar-gestures://off": setting = false
        default: return
        }
        openedFromControl = true
        hub.setGesturesEnabled(setting)
        overlay.show(.gestureState(hub.gesturesEnabled))
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if hasLaunched && !popover.isShown && !menuTracking { openMenu() }
        return true
    }

    private func openMenu() {
        guard !menuRequested else { return }
        menuRequested = true
        let temporary = !status.isVisible
        if temporary { status.isVisible = true }
        // Allow AppKit to attach the temporary status item before opening
        // its menu. It also anchors the settings and practice popovers.
        DispatchQueue.main.asyncAfter(deadline:.now() + (temporary ? 0.15 : 0)) { [weak self] in
            guard let self else { return }
            self.menuRequested = false
            self.status?.button?.performClick(nil)
            self.restoreIconVisibility()
        }
    }

    private func restoreIconVisibility() {
        // The native menu closes before dispatching its selected action.
        DispatchQueue.main.asyncAfter(deadline:.now() + 0.25) { [weak self] in
            guard let self, !self.menuRequested, !self.menuTracking, !self.popover.isShown else { return }
            self.status?.isVisible = self.hub.showMenuBarIcon
        }
    }

    private func configureMenu() {
        menu.autoenablesItems = false
        gestures.autoenablesItems = false
        menu.delegate = self
        let header = NSMenuItem()
        header.view = gauge
        menu.addItem(header)
        menu.addItem(.separator())
        func add(_ key:String, _ label:String, _ selector:Selector?, _ shortcut:String = "",
                 to submenu: NSMenu? = nil) {
            let item = NSMenuItem(title:label,action:selector,keyEquivalent:shortcut)
            item.target = self
            item.identifier = NSUserInterfaceItemIdentifier(key)
            (submenu ?? menu).addItem(item)
            items[key] = item
        }
        add("practice","试用手势…",#selector(practice),"t")
        add("gestures","触控板手势",nil)
        items["gestures"]?.submenu = gestures
        add("brightness","左侧滑动调屏幕亮度",#selector(toggleBrightness),to:gestures)
        add("volume","右侧滑动调音量",#selector(toggleVolume),to:gestures)
        add("keyboard","两侧同时滑动调键盘亮度",#selector(toggleKeyboard),to:gestures)
        items["keyboard"]?.toolTip = "左右边缘各放一指，同时上滑调亮键盘背光，下滑调暗。"
        add("seek","下缘横滑调进度",#selector(toggleSeek),to:gestures)
        add("close","右上角重按关窗",#selector(toggleClose),to:gestures)
        gestures.addItem(.separator())
        add("access","允许关闭窗口…",#selector(allowClose),to:gestures)
        add("login","登录时启动",#selector(toggleLogin))
        add("icon","显示菜单栏图标",#selector(toggleIcon))
        menu.addItem(.separator())
        add("pause","暂停手势",#selector(pause),"p")
        add("settings","手势设置…",#selector(tune),",")
        menu.addItem(.separator())
        let quit = NSMenuItem(title:"退出轻叩",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        quit.target = NSApp
        menu.addItem(quit)
        status.menu = menu
        refreshItems()
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuTracking = true
        overlay.hide()
        hub.showPanel()
        refreshItems()
        refreshLevel()
    }
    func menuDidClose(_ menu: NSMenu) {
        menuTracking = false
        if !popover.isShown { hub.hidePanel() }
        restoreIconVisibility()
    }

    private func refreshItems() {
        let settings = hub.settings
        items["brightness"]?.state = settings.brightnessEnabled ? .on : .off
        items["volume"]?.state = settings.volumeEnabled ? .on : .off
        items["keyboard"]?.state = settings.keyboardEnabled ? .on : .off
        items["seek"]?.state = settings.seekEnabled ? .on : .off
        items["close"]?.state = settings.closeEnabled ? .on : .off
        items["access"]?.title = hub.hasPermission ? "管理窗口权限…" : "允许关闭窗口…"
        items["login"]?.state = hub.login == .enabled ? .on : (hub.login == .requiresApproval ? .mixed : .off)
        items["login"]?.title = hub.login == .requiresApproval ? "允许登录时启动…" : "登录时启动"
        items["icon"]?.state = hub.showMenuBarIcon ? .on : .off
        items["practice"]?.isEnabled = hub.state == .active
        switch hub.state {
        case .paused: items["pause"]?.title = "继续手势"
        case .failed: items["pause"]?.title = "重新连接"
        default: items["pause"]?.title = "暂停手势"
        }
    }

    private func refreshLevel() {
        if hub.state == .active {
            let order = [metric] + Gauge.Metric.allCases.filter { $0 != metric }
            let enabled = order.filter { $0.isEnabled(in: hub.settings) }
            value = nil
            for candidate in enabled.isEmpty ? order : enabled {
                metric = candidate
                if let reading = hub.readLevel(candidate) {
                    value = reading
                    break
                }
            }
        }
        gauge.update(hub.state, metric, value)
    }

    private func showLevel(_ result: Feedback) {
        switch result {
        case .brightness(let n): metric = .light; value = n
        case .volume(let n): metric = .sound; value = n
        case .keyboard(let n): metric = .keyboard; value = n
        default: return
        }
        gauge.update(hub.state,metric,value)
    }

    private func showState(_ state: Connection) {
        guard let button = status?.button else { return }
        let img: NSImage?
        if state == .active || state == .starting {
            img = NSImage(size: NSSize(width: 20, height: 17), flipped: false) { _ in
                NSColor.black.set()
                let pad = NSBezierPath(roundedRect: NSRect(x: 1, y: 2, width: 18, height: 13),
                                       xRadius: 3.4, yRadius: 3.4)
                pad.lineWidth = 1.45
                pad.stroke()
                for x in [4.1,14.2] {
                    NSBezierPath(roundedRect: NSRect(x: x, y: 5, width: 1.7, height: 7),
                                 xRadius: 0.85, yRadius: 0.85).fill()
                }
                return true
            }
        } else {
            img = NSImage(systemSymbolName: state == .paused ? "pause.circle" : "exclamationmark.triangle",
                          accessibilityDescription: nil)
        }
        img?.isTemplate = true
        button.image = img
        button.toolTip = "轻叩 · \(state.label)"
        if case .failed(let message) = state { button.toolTip = message }
        button.setAccessibilityLabel("轻叩，\(state.label)")
        gauge.update(state, metric, value)
        refreshItems()
        if state == .active && menuTracking { refreshLevel() }
    }

    @objc private func toggleBrightness() { hub.settings.brightnessEnabled.toggle(); refreshItems() }
    @objc private func toggleVolume() { hub.settings.volumeEnabled.toggle(); refreshItems() }
    @objc private func toggleKeyboard() { hub.settings.keyboardEnabled.toggle(); refreshItems() }
    @objc private func toggleSeek() { hub.settings.seekEnabled.toggle(); refreshItems() }
    @objc private func toggleClose() { hub.settings.closeEnabled.toggle(); refreshItems() }
    @objc private func toggleLogin() { hub.toggleLogin(); refreshItems() }
    @objc private func toggleIcon() { hub.showMenuBarIcon.toggle() }
    @objc private func allowClose() { hub.requestPermission() }
    @objc private func pause() {
        if case .failed = hub.state { hub.start() }
        else { hub.togglePause() }
    }
    @objc private func practice() { schedulePanel(practice:true) }
    @objc private func tune() { schedulePanel(practice:false) }

    private func schedulePanel(practice:Bool) {
        // End native menu tracking before attaching a secondary popover.
        DispatchQueue.main.async { [weak self] in self?.openPanel(practice:practice) }
    }

    static func panelHeight(ideal: CGFloat, anchor: NSRect, visible: NSRect) -> CGFloat {
        // Space for the native popover border, arrow, and a gap above the Dock.
        let room = min(anchor.minY, visible.maxY) - visible.minY - 36
        return min(ceil(ideal), max(1, floor(room)))
    }

    private func openPanel(practice:Bool) {
        guard let button = status?.button, let window = button.window,
              let screen = window.screen, !popover.isShown, !menuTracking else { return }
        if practice && hub.state != .active { return }
        hub.showPanel()
        if practice { hub.changePractice() }
        popover.behavior = practice ? .applicationDefined : .transient
        // AppKit positions a new hosting controller using its initial 320pt
        // frame. A later SwiftUI resize can push the title above the display.
        // Measure before showing, then keep the viewport stable across pages.
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        var panel = MainPanel(hub: hub, done: { [weak self] in self?.dismissPanel() })
        let host = NSHostingController(rootView: panel)
        host.sizingOptions = []
        let ideal = host.sizeThatFits(in: NSSize(width: MainPanel.width, height: 2000))
        let height = Self.panelHeight(ideal: ideal.height, anchor: anchor, visible: screen.visibleFrame)
        let size = NSSize(width: MainPanel.width, height: height)
        panel.viewportHeight = height
        host.rootView = panel
        host.view.setFrameSize(size)
        popover.contentViewController = host
        popover.contentSize = size
        status.menu = nil
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps:true) }
        popover.show(relativeTo:button.bounds,of:button,preferredEdge:button.isFlipped ? .maxY : .minY)
        if popover.isShown { popover.contentViewController?.view.window?.makeKey() }
        else { status.menu = menu; hub.hidePanel() }
    }
    @objc func dismissPanel() {
        if popover.isShown { popover.performClose(nil) }
    }
    func popoverDidClose(_ notification: Notification) {
        status?.menu = menu
        hub.hidePanel()
        restoreIconVisibility()
    }
    @objc private func sleep() {
        menu.cancelTrackingWithoutAnimation()
        dismissPanel()
        overlay.hide()
        hub.setSleeping(true)
    }
    @objc private func wake() { hub.setSleeping(false) }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        overlay.hide()
        hub.stop()
        hub.permissions.cancel()
        if presentOnStart { GestureControlHost.stop() }
        if let status { NSStatusBar.system.removeStatusItem(status) }
    }
}
