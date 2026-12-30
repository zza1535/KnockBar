import AppKit
import SwiftUI

@MainActor final class TestPlayback: PlaybackControlling {
    var captures = 0
    var jumps: [Double] = []
    var available = true
    var timeline: ScriptMediaState? = .init(elapsed: 90, duration: 180, id: "test")
    func capture(biliStep: Int) async -> PlaybackTarget? {
        captures += 1
        try? await Task.sleep(for: .milliseconds(15))
        guard available else { return nil }
        return PlaybackTarget(timeline: timeline) { _ in fatalError("Test must not send a media command") }
    }
    func commit(_ target: PlaybackTarget, offset: Double) async -> SeekResult {
        jumps.append(offset)
        return .sent
    }
}

@MainActor final class SimulatedActions: ActionPerforming {
    var accessibilityGranted = false
    var light = 0.5
    var volume = 0.5
    var keyboard = 0.5
    var keyboardAvailable = true
    var keyboardWrites = 0
    var prepared = false
    var samples: [HapticStrength] = []
    var ticks: Int { samples.count }
    var closes = 0
    var prepares = 0
    var messages = [Feedback]()
    func requestAccessibility() { fatalError("No authorization request expected") }
    func adjustBrightness(by delta:Double) -> Result<Double,ActionError> {
        light += delta
        return .success(light)
    }
    func adjustVolume(by delta: Double) -> Result<Double,ActionError> {
        volume += delta
        return .success(volume)
    }
    func adjustKeyboardBrightness(by delta: Double) -> Result<Double,ActionError> {
        if delta != 0 { keyboardWrites += 1 }
        guard keyboardAvailable else { return .failure(.keyboard) }
        keyboard = min(1, max(0, keyboard + delta))
        return .success(keyboard)
    }
    func prepareClose() { prepared = true; prepares += 1 }
    func cancelClose() { prepared = false }
    func closeFrontWindow() -> Result<Void,ActionError> {
        guard prepared else { return .failure(.changed) }
        guard accessibilityGranted else { return .failure(.permission) }
        closes += 1
        return .success(())
    }
}

@main @MainActor
enum MenuTests {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.applicationIconImage = NSImage(contentsOfFile:"Resources/Knock.icns")
        let suite = "local.knockbar.tests." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        prefs.set(["brightness":true, "volume":true, "seek":true, "close":true], forKey:"gestures")
        check(GestureSettings.load(prefs).keyboardEnabled, "keyboard defaults on for pre-1.9 preferences")
        let fake = SimulatedActions()
        let playback = TestPlayback()
        let access = PermissionCenter(defaults: prefs) { item, prompt in
            precondition(!prompt, "Menu tests must not ask for real permissions")
            switch item {
            case .safari: return .granted
            case .bilibili: return .needsConsent
            case .vlc, .spotify: return .notInstalled
            default: return .waitingForLaunch
            }
        }
        let hub = Hub(actions:fake, defaults:prefs, playback:playback, permissions:access)
        hub.onHaptic = { fake.samples.append($0) }
        let delegate = AppDelegate(hub:hub, presentOnStart:false)
        app.delegate = delegate
        Task { @MainActor in
            try? await Task.sleep(for:.milliseconds(220))
            await exercise(delegate,fake,prefs,playback)
            prefs.removePersistentDomain(forName:suite)
            app.terminate(nil)
        }
        app.run()
    }

    static func check(_ ok:Bool,_ message:String) {
        if !ok { print("Failure: \(message)"); exit(1) }
    }

    static func snapshot(_ view:NSView,_ name:String) {
        view.layoutSubtreeIfNeeded()
        let rect = view.bounds
        let cg = CGContext(data:nil, width:Int(rect.width*2), height:Int(rect.height*2),
                           bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,
                           bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        cg.scaleBy(x:2,y:2)
        let graphics = NSGraphicsContext(cgContext:cg, flipped:false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            if !name.hasPrefix("hud") {
                // This app never captures the desktop under its translucent views.
                // Use an opaque system backdrop only for saved documentation.
                let outline = NSBezierPath(roundedRect:rect, xRadius:14, yRadius:14)
                NSColor.windowBackgroundColor.setFill()
                outline.fill()
                outline.addClip()
            }
            view.displayIgnoringOpacity(rect,in:graphics)
        }
        NSGraphicsContext.restoreGraphicsState()
        let rep = NSBitmapImageRep(cgImage:cg.makeImage()!)
        let url = URL(fileURLWithPath:".build/\(name).png")
        try! rep.representation(using:.png, properties:[:])!.write(to:url)
    }

    static func invoke(_ menu:NSMenu, _ key:String) {
        guard let index = menu.items.firstIndex(where: { $0.identifier?.rawValue == key }) else { fatalError(key) }
        check(menu.items[index].isEnabled, "disabled action " + key)
        menu.performActionForItem(at:index)
    }

    static func checkPosition(_ delegate: AppDelegate, _ label: String) {
        let popover = delegate.popover
        let content = popover.contentViewController!.view
        let window = content.window!
        let anchor = delegate.status.button!.window!
        let area = anchor.screen!.visibleFrame
        let box = window.convertToScreen(content.convert(content.bounds, to: nil))
        print(label, "content", box, "visible", area)
        check(content.bounds.size == popover.contentSize, label + " initial and final dimensions")
        check(area.insetBy(dx: -1, dy: -1).contains(box), label + " visible on the status item's display")
        check(box.maxY <= anchor.frame.minY + 1, label + " below menu bar")
    }

    // Observe the menu and host using the isolated preferences suite. Do not
    // publish a Darwin state or change the real app's controls in this test.
    static func checkMasterSwitch(_ delegate: AppDelegate, _ simulated: SimulatedActions,
                                  _ prefs: UserDefaults) async {
        let hub = delegate.hub
        let menu = delegate.menu
        let pause = menu.items.first { $0.identifier?.rawValue == "pause" }!
        let practice = menu.items.first { $0.identifier?.rawValue == "practice" }!
        let activeTitle = pause.title
        let original = hub.settings
        let savedHandler = hub.onGesturesEnabledChanged
        var changes: [Bool] = []
        hub.onGesturesEnabledChanged = { changes.append($0) }
        defer {
            hub.onGesturesEnabledChanged = savedHandler
            delegate.overlay.hide()
        }
        func request(_ url: String) {
            delegate.application(NSApp, open: [URL(string: url)!])
        }
        func expect(_ enabled: Bool, _ expectedChanges: [Bool], _ reason: String) {
            check(hub.gesturesEnabled == enabled && hub.state == (enabled ? .active : .paused),
                  reason + " — running state")
            check(practice.isEnabled == enabled && (pause.title == activeTitle) == enabled,
                  reason + " — menu state")
            check(changes == expectedChanges, reason + " — single publication per transition")
            let restored = Hub(actions: simulated, defaults: prefs)
            check(restored.gesturesEnabled == enabled, reason + " — persistence")
            check(restored.settings == hub.settings && restored.strength == hub.strength &&
                  restored.hapticsEnabled == hub.hapticsEnabled, reason + " — independent settings")
        }

        expect(true, [], "initial master switch")
        let toggle = URL(string:"knockbar-gestures://toggle")!
        delegate.application(NSApp, open: [toggle,toggle])
        for url in ["knockbar-slide://off", "knockbar-slide://toggle", "knockbar-gestures://toggle?other",
                    "knockbar-gestures://off/", "knockbar-gestures://off#extra", "knockbar-gestures://unknown"] {
            request(url)
            check(hub.hapticsEnabled, "unrecognized action changed haptics: " + url)
            expect(true, [], "ignore " + url)
        }
        hub.settings.brightnessEnabled = false
        hub.settings.seekEnabled = false
        hub.settings.closeEnabled = false
        hub.hapticsEnabled = false
        hub.strength = .strong
        let selected = hub.settings
        expect(true, [], "customization is independent")
        request("knockbar-gestures://off")
        request("knockbar-gestures://off")
        request("knockbar-slide://on")
        expect(false, [false], "idempotent off")
        check(hub.settings == selected && !hub.hapticsEnabled && hub.strength == .strong,
              "preserve selected gestures and feedback when paused")
        hub.hapticsEnabled = true
        hub.selectStrength(.light)
        expect(false, [false], "changing haptics must not resume gestures")
        check(simulated.samples.isEmpty, "no strength preview while paused")
        hub.hapticsEnabled = false
        request("knockbar-gestures://on")
        request("knockbar-gestures://on")
        expect(true, [false,true], "idempotent on")
        check(hub.settings == selected && !hub.hapticsEnabled && hub.strength == .light,
              "resuming must retain per-gesture choices")
        request(toggle.absoluteString)
        expect(false, [false,true,false], "toggle off")
        request(toggle.absoluteString)
        expect(true, [false,true,false,true], "toggle on")
        hub.settings = original
        hub.hapticsEnabled = true
        hub.strength = .medium
        changes.removeAll()

        if #available(macOS 27.0, *) {
            let savedApply = GestureControlHost.apply
            GestureControlHost.apply = { hub.setGesturesEnabled($0) }
            defer { GestureControlHost.apply = savedApply }
            let intent = ApplyGestureState()
            intent.value = false
            _ = try! await intent.perform()
            _ = try! await intent.perform()
            expect(false, [false], "Control Center off twice")
            invoke(menu, "pause")
            expect(true, [false,true], "menu resumes a Control Center pause")
            invoke(menu, "pause")
            expect(false, [false,true,false], "menu publishes paused state")
            intent.value = true
            _ = try! await intent.perform()
            _ = try! await intent.perform()
            expect(true, [false,true,false,true], "Control Center resumes a menu pause")
            check(hub.settings == original && hub.hapticsEnabled && hub.strength == .medium,
                  "menu and widget only control the master switch")
        }
    }

    // Capture only views of this app, never other windows or desktop pixels.
    static func captureNativeMenu(_ delegate:AppDelegate) {
        let timer = Timer(timeInterval: 0.4, repeats:false) { _ in
            MainActor.assumeIsolated {
                let header = delegate.gauge
                if let root = header.window?.contentView, root.bounds.width < 520, root.bounds.height < 600 {
                    print("Live menu, content: \(root.bounds.size), header: \(header.bounds.size)")
                    snapshot(root, "menu")
                    header.update(.active,.sound,1)
                    snapshot(root, "full")
                    header.update(.active,.light,0.5)
                }
                delegate.menu.cancelTrackingWithoutAnimation()
            }
        }
        RunLoop.main.add(timer,forMode:.common)
        RunLoop.main.add(timer,forMode:.eventTracking)
        delegate.status.button?.performClick(nil)
    }

    static func exercise(_ delegate:AppDelegate, _ simulated:SimulatedActions,_ prefs:UserDefaults,
                         _ playback:TestPlayback) async {
        let hub = delegate.hub
        let popover = delegate.popover
        popover.animates = false
        print("Connected to Force Touch trackpad: \(hub.state)")
        check(hub.state == .active,"connection")
        let button = delegate.status.button!
        let menu = delegate.menu
        let gauge = delegate.gauge
        check(delegate.status.isVisible && button.image != nil && button.bounds.width > 0,"status item")
        check(delegate.status.menu === menu && menu.items[0].view === gauge,"native menu with custom header")
        check(menu.items.contains { $0.identifier?.rawValue == "login" }, "login item is available")
        let sub = menu.items.first(where: { $0.identifier?.rawValue == "gestures" })!.submenu!
        print("Variable haptics available: \(hub.supportsHapticStrength)")
        check(hub.hapticsEnabled && hub.strength == .medium,"haptics default")
        check(menu.items.allSatisfy { $0.identifier?.rawValue != "haptics" }, "toggle moved")
        await checkMasterSwitch(delegate,simulated,prefs)
        hub.selectStrength(.strong)
        hub.selectStrength(.strong)
        hub.selectStrength(.medium)
        check(simulated.samples == (hub.supportsHapticStrength ? [.strong,.medium] : []),"strength selection preview")
        simulated.samples.removeAll()
        hub.strength = .light
        check(Hub(actions:simulated,defaults:prefs).strength == .light,"light persists")
        delegate.menuWillOpen(menu)
        check(gauge.metric == .light && gauge.percent == 50,"read-only initial brightness")
        check(gauge.frame.width == 272 && gauge.frame.height == 102, "compact menu")
        delegate.menuDidClose(menu)
        captureNativeMenu(delegate)
        try? await Task.sleep(for:.milliseconds(450))
        hub.hapticsEnabled.toggle()
        check(!hub.hapticsEnabled && !prefs.bool(forKey:"hapticsEnabled"), "haptics toggle")
        hub.hapticsEnabled.toggle()
        check(hub.hapticsEnabled && prefs.bool(forKey:"hapticsEnabled"), "persisted haptics")
        invoke(sub,"brightness")
        check(!hub.settings.brightnessEnabled, "brightness submenu")
        invoke(sub,"brightness")
        invoke(sub,"volume")
        check(!hub.settings.volumeEnabled, "volume submenu")
        invoke(sub,"volume")
        invoke(sub,"keyboard")
        check(!hub.settings.keyboardEnabled && !GestureSettings.load(prefs).keyboardEnabled,
              "keyboard submenu persists separately from the single-finger edges")
        invoke(sub,"keyboard")
        invoke(sub,"seek")
        check(!hub.settings.seekEnabled && !GestureSettings.load(prefs).seekEnabled, "seek preference")
        invoke(sub,"seek")
        invoke(sub,"close")
        check(!hub.settings.closeEnabled, "close submenu")
        invoke(sub,"close")
        hub.onFeedback = { simulated.messages.append($0) }
        invoke(menu,"practice")
        try? await Task.sleep(for:.milliseconds(240))
        check(popover.isShown && hub.practicing && popover.behavior == .applicationDefined, "practice open")
        checkPosition(delegate, "Practice")
        let root = popover.contentViewController!.view
        check(root.bounds.width == 302,"practice width")
        root.appearance = NSAppearance(named:.aqua)
        var t = 1.0
        func touch(_ x:Double,_ y:Double,_ pressure:Double=24, dt:Double=0.04) {
            t += dt
            hub.receive(PadFrame(time:t,count:1,x:x,y:y,pressure:pressure))
        }
        func up() {t += 0.04; hub.receive(PadFrame(time:t,count:0))}
        func pair(_ y: Double, left: Double = 0.03, right: Double = 0.97) {
            t += 0.03
            hub.receive(PadFrame(time:t,count:2,x:left,y:y,pressure:30,id:1,
                                 second: PadContact(x:right,y:y,pressure:27,id:2)))
        }
        func slide(_ x:Double,_ origin:Double,_ step:Double) {
            up()
            for i in 0...5 { touch(x,origin+step*Double(i)) }
            up()
        }
        func press() {
            up()
            for _ in 0...18 { touch(0.948,0.914,350) }
        }
        slide(0.03,0.16,0.07)
        check(hub.demoBrightness > 0.8 && simulated.light == 0.5,"brightness simulation")
        check(simulated.samples == [.light],"light mode and rate limiting")
        hub.strength = .strong
        check(Hub(actions:simulated,defaults:prefs).strength == .strong,"strong persists")
        try? await Task.sleep(for:.milliseconds(85))
        slide(0.96,0.83,-0.08)
        check(simulated.samples == [.light, .strong],"strong volume practice")
        hub.strength = .medium
        check(hub.demoVolume < 0.15 && simulated.volume == 0.5,"volume simulation")
        hub.hapticsEnabled = false
        touch(0.28,0.035)
        for i in 1...6 { touch(0.28 + 0.08 * Double(i),0.035) }
        up()
        check(hub.demoElapsed == 142 && hub.practiceJump == 52 && playback.captures == 0,
              "practice must never look up a player")
        try? await Task.sleep(for:.milliseconds(100))
        snapshot(root,"practice")
        pair(0.48)
        try? await Task.sleep(for:.milliseconds(34))
        pair(0.56)
        check(hub.contact?.isPair == true && hub.practiceResult == .keyboard(hub.demoKeyboard) &&
              abs(hub.demoKeyboard - 0.58) < 0.0001 && simulated.keyboardWrites == 0 &&
              hub.peak == 0 && playback.captures == 0,
              "paired practice changes only the simulated keyboard (practicing=\(hub.practicing), level=\(hub.demoKeyboard), contact=\(hub.contact?.count ?? 0), peak=\(hub.peak))")
        try? await Task.sleep(for:.milliseconds(55))
        snapshot(root,"practice-keyboard")
        up()
        touch(0.07,0.035)
        touch(0.96,0.035)
        check(hub.demoElapsed == hub.demoDuration,"fast slide clamps the practice preview")
        touch(0.07,0.035)
        up()
        check(hub.demoElapsed == 142 && hub.practiceJump == 0,"practice reversal after saturation")
        hub.hapticsEnabled = true
        press()
        check(hub.practiceResult == .closed && simulated.prepares == 0 && simulated.closes == 0,"close simulation")
        try? await Task.sleep(for:.milliseconds(100))
        snapshot(root,"practice-close")
        check(simulated.ticks == 2,"no feedback on corner press")
        up()
        delegate.dismissPanel()
        try? await Task.sleep(for:.milliseconds(160))
        check(!hub.practicing && simulated.messages.isEmpty && delegate.status.menu === menu, "practice exit")
        invoke(menu,"settings")
        try? await Task.sleep(for:.milliseconds(220))
        check(popover.isShown && !hub.practicing, "settings open")
        let options = popover.contentViewController!.view
        options.appearance = NSAppearance(named:.aqua)
        try? await Task.sleep(for:.milliseconds(80))
        snapshot(options,"settings")
        checkPosition(delegate, "Pinned settings")
        let area = NSRect(x: -1920, y: 190, width: 1920, height: 370)
        let bar = NSRect(x: -420, y: 560, width: 38, height: 30)
        let limited = AppDelegate.panelHeight(ideal: options.bounds.height, anchor: bar, visible: area)
        check(limited == 334, "small display height including menu and dock")
        let small = NSHostingView(rootView: MainPanel(hub: hub, done: {}, viewportHeight: limited))
        small.appearance = NSAppearance(named: .aqua)
        small.frame = NSRect(origin: .zero, size: small.fittingSize)
        check(small.bounds.size == NSSize(width: 302, height: limited), "constrained viewport fits screen")
        snapshot(small, "settings-compact")
        let video = NSHostingView(rootView: MainPanel(hub: hub, done: {}, showVideoSetup: true))
        video.appearance = NSAppearance(named:.aqua)
        video.frame = NSRect(origin:.zero, size:video.fittingSize)
        check(video.bounds.width == 302 && video.bounds.height < 555, "video setup fits screen")
        print("Video setup:", video.bounds.size)
        snapshot(video, "video-setup")
        hub.permissions.refresh()
        try? await Task.sleep(for:.milliseconds(40))
        let rights = NSHostingView(rootView: MainPanel(hub: hub, done: {}, showPermissions: true))
        rights.appearance = NSAppearance(named:.aqua)
        try? await Task.sleep(for:.milliseconds(60))
        rights.frame = NSRect(origin:.zero, size:rights.fittingSize)
        check(rights.bounds.width == 302 && rights.bounds.height < 555, "permissions fit screen")
        snapshot(rights,"permissions")
        check(hub.biliStep == 5, "initial Bilibili shortcut step")
        hub.biliStep = 10
        check(Hub(actions:simulated,defaults:prefs).biliStep == 10, "Bilibili shortcut preference")
        hub.biliStep = 5
        hub.hapticsEnabled = false
        hub.selectStrength(.strong)
        check(hub.gesturesEnabled && hub.state == .active && !hub.hapticsEnabled &&
              hub.strength == .strong && simulated.ticks == 2, "settings haptics are independent")
        hub.strength = .medium
        hub.hapticsEnabled = true
        hub.settings.edgeWidth = 0.10
        hub.settings.closePressure = 300
        check(GestureSettings.load(prefs)==hub.settings,"preference round-trip")
        simulated.accessibilityGranted = true
        hub.updatePermission()
        options.appearance = NSAppearance(named:.darkAqua)
        try? await Task.sleep(for:.milliseconds(140))
        snapshot(options,"dark")

        check(popover.isShown, "settings remained visible before corner test")
        press()
        check(simulated.prepares == 0 && simulated.closes == 0,"popover prevents closing other windows")
        popover.performClose(nil)
        try? await Task.sleep(for:.milliseconds(120))
        touch(0.95,0.91,350)
        up()
        check(simulated.prepares == 0,"wait for release after dismiss")
        slide(0.04,0.1,0.07)
        check(simulated.samples == [.light,.strong,.medium], "medium brightness haptic")
        check(gauge.percent == 85 && gauge.metric == .light, "brightness gauge update")
        try? await Task.sleep(for:.milliseconds(85))
        hub.feedbackEnabled = false
        let visibleCount = simulated.messages.count
        slide(0.96,0.87,-0.07)
        check(simulated.messages.count == visibleCount && simulated.ticks == 4, "haptics independent of HUD")
        check(gauge.percent == 15 && gauge.metric == .sound, "sound gauge update without HUD")
        hub.feedbackEnabled = true
        check(abs(simulated.light - 0.85) < 0.0001,"coalesced brightness")
        check(abs(simulated.volume - 0.15) < 0.0001,"coalesced output")
        press()
        check(simulated.closes == 1 && simulated.prepares == 2,"single close + volume from top corner")
        up()
        // A second touch discards the queued tail and blocks until all fingers lift.
        touch(0.03,0.45)
        touch(0.03,0.51)
        let beforeSecond = simulated.light
        t += 0.01
        hub.receive(PadFrame(time:t,count:2))
        touch(0.03,0.72)
        up()
        check(beforeSecond == simulated.light,"cancel queued tail on second finger")
        try? await Task.sleep(for:.milliseconds(85))
        let beforePair = (simulated.light, simulated.volume, simulated.prepares, simulated.closes)
        let ticksBeforePair = simulated.ticks
        touch(0.03,0.29)
        pair(0.30)
        pair(0.36)
        pair(0.44)
        pair(0.51)
        touch(0.03,0.52)
        touch(0.03,0.71)
        up()
        check(abs(simulated.keyboard - 0.71) < 0.0001 && gauge.metric == .keyboard && gauge.percent == 71 &&
              simulated.messages.last == .keyboard(simulated.keyboard) && simulated.ticks > ticksBeforePair,
              "keyboard slide flushes on first lift, updates gauge, haptics and HUD")
        check((simulated.light, simulated.volume, simulated.prepares, simulated.closes) == beforePair &&
              playback.captures == 0, "no single-finger action during or after a paired gesture")
        delegate.menuWillOpen(menu)
        check(gauge.metric == .keyboard && gauge.percent == 71, "menu refresh reads keyboard brightness")
        delegate.menuDidClose(menu)
        let beforeDisabled = simulated.keyboardWrites
        invoke(sub,"keyboard")
        pair(0.61); pair(0.54); up()
        invoke(sub,"keyboard")
        pair(0.43,left:0.4,right:0.5); pair(0.50,left:0.4,right:0.5); up()
        check(simulated.keyboardWrites == beforeDisabled, "off switch and ordinary two-finger scroll")
        invoke(sub,"brightness")
        invoke(sub,"volume")
        pair(0.75); pair(0.65); up()
        check(abs(simulated.keyboard - 0.61) < 0.0001, "both single edges can be disabled independently")
        invoke(sub,"brightness")
        invoke(sub,"volume")
        simulated.keyboardAvailable = false
        pair(0.24); pair(0.30); up()
        check(simulated.messages.last == .issue(ActionError.keyboard.localizedDescription),
              "keyboard unavailable reports an error without adjusting another level")
        simulated.keyboardAvailable = true
        try? await Task.sleep(for:.milliseconds(85))
        let firstTick = simulated.ticks
        touch(0.35,0.03)
        touch(0.45,0.03,dt:0.10)
        try? await Task.sleep(for:.milliseconds(70))
        touch(0.55,0.03,dt:0.10)
        check(simulated.messages.last == .playback(elapsed:102,duration:180) &&
              simulated.ticks > firstTick && playback.jumps.isEmpty, "seek preview and haptics")
        up()
        try? await Task.sleep(for:.milliseconds(55))
        check(playback.jumps == [12] && playback.captures == 1, "one lookup and one seek on release")
        playback.timeline = nil
        touch(0.65,0.04)
        touch(0.55,0.04)
        up()
        try? await Task.sleep(for:.milliseconds(70))
        check(playback.jumps == [12,-13] && simulated.messages.last == .skip(-13), "relative fast swipe")
        touch(0.05,0.04)
        touch(0.95,0.04)
        try? await Task.sleep(for:.milliseconds(65))
        check(simulated.messages.last == .skip(120), "fast slide upper limit")
        touch(0.05,0.04)
        up()
        try? await Task.sleep(for:.milliseconds(65))
        check(playback.jumps == [12,-13], "reverse to origin cancels even after saturation")
        playback.timeline = .init(elapsed: 177, duration: 180, id: "test")
        touch(0.3,0.03)
        touch(0.4,0.03)
        up()
        try? await Task.sleep(for:.milliseconds(70))
        check(playback.jumps == [12,-13,3], "clamp at end of timeline")
        touch(0.3,0.03)
        touch(0.4,0.03)
        t += 0.02
        hub.receive(PadFrame(time:t,count:2))
        up()
        touch(0.3,0.03)
        touch(0.4,0.03)
        touch(0.5,0.27)
        up()
        try? await Task.sleep(for:.milliseconds(65))
        check(playback.jumps == [12,-13,3], "cancel seek on second contact or edge exit")
        playback.available = false
        let beforeIdle = simulated.messages.count
        touch(0.35,0.03)
        touch(0.44,0.03)
        up()
        try? await Task.sleep(for:.milliseconds(65))
        check(simulated.messages.count == beforeIdle && playback.jumps == [12,-13,3], "idle no-op")
        playback.available = true
        touch(0.3,0.03)
        touch(0.4,0.03)
        up()
        let retained = hub.settings
        let previous = (simulated.light, simulated.volume, simulated.prepares, simulated.closes, simulated.ticks)
        invoke(menu,"pause")
        hub.setGesturesEnabled(false)
        check(!hub.gesturesEnabled && hub.state == .paused,"pause")
        let pausedWrites = simulated.keyboardWrites
        pair(0.38); pair(0.46); up()
        check(simulated.keyboardWrites == pausedWrites, "master switch prevents keyboard writes")
        slide(0.04,0.1,0.06)
        slide(0.96,0.75,-0.05)
        touch(0.3,0.03)
        touch(0.4,0.03)
        up()
        press()
        up()
        try? await Task.sleep(for:.milliseconds(80))
        check(playback.jumps == [12,-13,3], "master switch cancels pending playback")
        check((simulated.light, simulated.volume, simulated.prepares, simulated.closes, simulated.ticks) == previous,
              "no brightness, volume, window or haptic activity while paused")
        invoke(menu,"pause")
        hub.setGesturesEnabled(true)
        check(hub.gesturesEnabled && hub.state == .active && hub.settings == retained,"reconnect")
        let beforeResume = simulated.light
        slide(0.04,0.6,-0.04)
        check(simulated.light < beforeResume, "gesture processing resumes")
        let center = NSWorkspace.shared.notificationCenter
        center.post(name:NSWorkspace.willSleepNotification,object:nil)
        check(hub.state == .starting,"sleep")
        center.post(name:NSWorkspace.didWakeNotification,object:nil)
        check(hub.state == .active,"wake")
        try? await Task.sleep(for:.milliseconds(90))
        let count = simulated.ticks
        hub.hapticsEnabled.toggle()
        slide(0.95,0.4,0.04)
        check(simulated.ticks == count && simulated.volume > 0.3,"disabled haptics still adjust")
        hub.hapticsEnabled.toggle()
        delegate.overlay.show(.volume(0.23))
        try? await Task.sleep(for:.milliseconds(110))
        if let window = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible && $0.ignoresMouseEvents && $0.frame.width == 300 }),
           let hud = window.contentView {
            snapshot(hud,"hud")
            delegate.overlay.show(.keyboard(0.62))
            try? await Task.sleep(for:.milliseconds(90))
            snapshot(hud,"hud-keyboard")
            delegate.overlay.show(.playback(elapsed:1218,duration:5475))
            try? await Task.sleep(for:.milliseconds(90))
            snapshot(hud,"hud-playback")
            delegate.overlay.show(.skip(-17))
            try? await Task.sleep(for:.milliseconds(90))
            snapshot(hud,"hud-skip")
            delegate.overlay.show(.issue("请先允许轻叩控制当前应用"))
            try? await Task.sleep(for:.milliseconds(90))
            snapshot(hud,"hud-message")
        } else { check(false,"nonactivating HUD") }
        delegate.overlay.hide()
        invoke(menu,"icon")
        try? await Task.sleep(for:.milliseconds(370))
        check(!delegate.status.isVisible && !hub.showMenuBarIcon &&
              !Hub(actions: simulated,defaults:prefs).showMenuBarIcon,"hide status icon persists")
        check(hub.state == .active,"hiding icon does not pause gestures")
        let timer = Timer(timeInterval:0.55, repeats:false) { _ in
            MainActor.assumeIsolated {
                check(delegate.status.isVisible && delegate.gauge.window?.isVisible == true,
                      "Finder reopen shows temporary menu")
                delegate.menu.cancelTrackingWithoutAnimation()
                invoke(delegate.menu,"settings")
            }
        }
        RunLoop.main.add(timer, forMode:.common)
        RunLoop.main.add(timer, forMode:.eventTracking)
        _ = delegate.applicationShouldHandleReopen(NSApp,hasVisibleWindows:false)
        try? await Task.sleep(for:.milliseconds(1000))
        check(popover.isShown && delegate.status.isVisible,"temporary menu keeps settings accessible")
        let iconItem = menu.items.first { $0.identifier?.rawValue == "icon" }!
        check(iconItem.state == .off, "temporary menu didn't silently pin the icon")
        let settingsView = popover.contentViewController!.view
        settingsView.appearance = NSAppearance(named: .aqua)
        checkPosition(delegate, "Temporary settings")
        check(settingsView.bounds.width == 302, "hidden icon settings width")
        snapshot(settingsView, "settings-hidden")
        let gestureState = hub.gesturesEnabled
        let loginStatus = hub.login
        hub.showMenuBarIcon = true
        try? await Task.sleep(for:.milliseconds(330))
        checkPosition(delegate, "Pinned from settings")
        check(iconItem.state == .on && popover.isShown && delegate.status.isVisible &&
              Hub(actions: simulated,defaults:prefs).showMenuBarIcon, "pin from settings persists and checks menu")
        delegate.dismissPanel()
        try? await Task.sleep(for:.milliseconds(380))
        check(delegate.status.isVisible && hub.showMenuBarIcon, "pinned after closing settings")
        invoke(menu,"settings")
        try? await Task.sleep(for:.milliseconds(240))
        check(popover.isShown, "can reopen settings while pinned")
        hub.showMenuBarIcon = false
        try? await Task.sleep(for:.milliseconds(330))
        checkPosition(delegate, "Unpinned from settings")
        check(iconItem.state == .off && popover.isShown && delegate.status.isVisible,
              "unpin keeps settings anchored until dismissed")
        delegate.dismissPanel()
        try? await Task.sleep(for:.milliseconds(440))
        check(!delegate.status.isVisible && !hub.showMenuBarIcon &&
              !Hub(actions: simulated,defaults:prefs).showMenuBarIcon, "hidden again after settings")
        check(hub.gesturesEnabled == gestureState && hub.login == loginStatus, "icon setting independent")
        invoke(menu,"icon")
        try? await Task.sleep(for:.milliseconds(360))
        check(delegate.status.isVisible && hub.showMenuBarIcon,"can restore status icon")
        print("Hidden status item, reopen, settings, dismissal and re-pin passed")
        print("Native menu, HUD, toggles, practice, haptic routing, gesture actions, pause, wake and reconnect passed")
    }
}
