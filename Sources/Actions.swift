import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio
import Darwin

enum ActionError: Error, LocalizedError {
    case display, brightness, keyboard, keyboardBrightness, output, volume, muted
    case permission, window, changed, unconfirmed

    var errorDescription: String? {
        switch self {
        case .display: "未找到正在使用的内置屏幕"
        case .brightness: "无法调节内置屏幕亮度"
        case .keyboard: "内置键盘背光不可用"
        case .keyboardBrightness: "无法调节键盘亮度"
        case .output: "当前输出设备不支持音量调节"
        case .volume: "音量调节失败，请检查输出设备"
        case .muted: "请先在输出设备上解除静音"
        case .permission: "请先允许轻叩控制当前应用"
        case .window: "当前窗口没有可用的关闭按钮"
        case .changed: "窗口已切换或手势已过期"
        case .unconfirmed: "未能确认关闭，请检查当前窗口"
        }
    }
}

// Resolve the private framework once. A missing symbol only disables brightness.
private struct DisplayServices {
    typealias Getter = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias Setter = @convention(c) (CGDirectDisplayID, Float) -> Int32
    let get: Getter
    let set: Setter

    init?() {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        guard let handle = dlopen(path, RTLD_LOCAL | RTLD_NOW),
              let read = dlsym(handle, "DisplayServicesGetBrightness"),
              let write = dlsym(handle, "DisplayServicesSetBrightness") else { return nil }
        get = unsafeBitCast(read, to: Getter.self)
        set = unsafeBitCast(write, to: Setter.self)
    }

    func builtInDisplay() -> CGDirectDisplayID? {
        var displays = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(displays.count), &displays, &count) == .success else {
            return nil
        }
        return displays.prefix(Int(count)).first {
            CGDisplayIsBuiltin($0) != 0 && CGDisplayIsActive($0) != 0
        }
    }
}

// Only the built-in keyboard is eligible. Resolve the private API lazily and
// check its Objective-C signatures before using optional dynamic dispatch.
@objc private protocol KeyboardBrightnessAPI {
    func copyKeyboardBacklightIDs() -> NSArray?
    func isKeyboardBuiltIn(_ id: UInt64) -> Bool
    func brightness(forKeyboard id: UInt64) -> Float
    func setBrightness(_ brightness: Float, forKeyboard id: UInt64) -> Bool
}

private struct KeyboardBacklight {
    private let client: AnyObject

    init?() {
        let path = "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness"
        guard dlopen(path, RTLD_LOCAL | RTLD_NOW) != nil,
              let type = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return nil }
        for selector in [#selector(KeyboardBrightnessAPI.copyKeyboardBacklightIDs),
                         #selector(KeyboardBrightnessAPI.isKeyboardBuiltIn),
                         #selector(KeyboardBrightnessAPI.brightness(forKeyboard:)),
                         #selector(KeyboardBrightnessAPI.setBrightness(_:forKeyboard:))] {
            let signature = protocol_getMethodDescription(KeyboardBrightnessAPI.self, selector, true, true)
            guard let expected = signature.types, let method = class_getInstanceMethod(type, selector),
                  let actual = method_getTypeEncoding(method), strcmp(expected, actual) == 0 else { return nil }
        }
        client = type.init()
    }

    func current() -> (id: UInt64, level: Double)? {
        guard let ids = client.copyKeyboardBacklightIDs?() as? [NSNumber],
              let id = ids.lazy.map(\.uint64Value).first(where: { client.isKeyboardBuiltIn?($0) == true }),
              let value = client.brightness?(forKeyboard: id), (0...1).contains(value) else { return nil }
        return (id, Double(value))
    }

    func set(_ level: Double, for id: UInt64) -> Bool {
        client.setBrightness?(Float(level), forKeyboard: id) == true
    }
}

// Some output devices quantize volume. Display brightness can also take a few
// frames to settle. Keep fractional deltas only within a short run on one device.
private struct Level<Device: Equatable> {
    let id: Device
    let target: Double
    let time = ProcessInfo.processInfo.systemUptime

    func base(for device: Device, reading: Double) -> Double {
        guard device == id, ProcessInfo.processInfo.systemUptime - time < 0.18,
              abs(target - reading) < 0.16 else { return reading }
        return target
    }
}

private struct AudioControl {
    let device: AudioObjectID
    let address: AudioObjectPropertyAddress

    init(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector,
         scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) {
        self.device = device
        address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                             mElement: kAudioObjectPropertyElementMain)
    }

    static var defaultOutput: AudioDeviceID? {
        let property = AudioControl(AudioObjectID(kAudioObjectSystemObject),
                                    kAudioHardwarePropertyDefaultOutputDevice,
                                    scope: kAudioObjectPropertyScopeGlobal)
        guard let id = property.read(), id != kAudioObjectUnknown else { return nil }
        return id
    }

    var exists: Bool {
        var key = address
        return AudioObjectHasProperty(device, &key)
    }

    var writable: Bool {
        var key = address
        var result = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(device, &key, &result) == noErr && result.boolValue
    }

    // These HAL properties are exactly four bytes (UInt32, AudioDeviceID or Float32).
    func read() -> UInt32? {
        var key = address
        var bits: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: bits))
        guard AudioObjectGetPropertyData(device, &key, 0, nil, &size, &bits) == noErr,
              size == MemoryLayout<UInt32>.size else { return nil }
        return bits
    }

    func write(_ value: UInt32) -> Bool {
        var key = address
        var bits = value
        let size = UInt32(MemoryLayout.size(ofValue: bits))
        return AudioObjectSetPropertyData(device, &key, 0, nil, size, &bits) == noErr
    }
}

@MainActor
final class SystemActions {
    private static let displays = DisplayServices()
    private static let keyboard = KeyboardBacklight()
    private var brightness: Level<CGDirectDisplayID>?
    private var keyboardBrightness: Level<UInt64>?
    private var volume: Level<AudioDeviceID>?
    private var pendingClose: Result<CloseTarget, ActionError>?
    private var requestedAccess = false

    // Zero delta is a read-only query, including when the device is muted.
    func adjustBrightness(by delta: Double) -> Result<Double, ActionError> {
        guard delta.isFinite, let api = Self.displays else { return .failure(.brightness) }
        guard let id = api.builtInDisplay() else { return .failure(.display) }
        var value: Float = 0
        guard api.get(id, &value) == 0, (0...1).contains(value) else { return .failure(.brightness) }
        let measured = Double(value)
        guard delta != 0 else { return .success(measured) }
        let base = brightness?.base(for: id, reading: measured) ?? measured
        let target = min(1, max(0.02, base + delta))
        guard api.set(id, Float(target)) == 0 else {
            brightness = nil
            return .failure(.brightness)
        }
        brightness = Level(id: id, target: target)
        return .success(target)
    }

    func adjustKeyboardBrightness(by delta: Double) -> Result<Double, ActionError> {
        guard delta.isFinite else { return .failure(.keyboardBrightness) }
        guard let api = Self.keyboard, let (id, measured) = api.current() else {
            keyboardBrightness = nil
            return .failure(.keyboard)
        }
        guard delta != 0 else { return .success(measured) }
        let base = keyboardBrightness?.base(for: id, reading: measured) ?? measured
        let target = min(1, max(0, base + delta))
        guard api.set(target, for: id) else {
            keyboardBrightness = nil
            return .failure(.keyboardBrightness)
        }
        keyboardBrightness = Level(id: id, target: target)
        return .success(target)
    }

    func adjustVolume(by delta: Double) -> Result<Double, ActionError> {
        guard delta.isFinite, let id = AudioControl.defaultOutput else { return .failure(.output) }
        // VirtualMainVolume preserves channel balance on outputs without a master fader.
        let options = [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyVolumeScalar]
        guard let control = options.lazy.map({ AudioControl(id, $0) }).first(where: { $0.exists && $0.writable }),
              let bits = control.read() else { return .failure(.output) }
        let measured = Double(Float(bitPattern: bits))
        guard (0...1).contains(measured) else { return .failure(.volume) }
        let mute = AudioControl(id, kAudioDevicePropertyMute)
        let hasMute = mute.exists
        guard let muteFlag = hasMute ? mute.read() : 0 else { return .failure(.volume) }
        let muted = muteFlag != 0
        guard delta != 0 else { return .success(muted ? 0 : measured) }
        if muted {
            volume = nil
            guard delta > 0 else { return .success(0) }
            guard mute.writable else { return .failure(.muted) }
        }
        let base = muted ? 0 : (volume?.base(for: id, reading: measured) ?? measured)
        // A merged burst of frames must not release mute at full volume.
        let target = min(muted ? 0.125 : 1, max(0, base + delta))
        // Lower the fader before releasing mute. Never restore a loud pre-mute level.
        guard control.write(Float(target).bitPattern) else {
            volume = nil
            return .failure(.volume)
        }
        if muted && !mute.write(0) { return .failure(.muted) }
        if target == 0 && hasMute && mute.writable { _ = mute.write(1) }
        volume = Level(id: id, target: target)
        return .success(target)
    }

    var accessibilityGranted: Bool { AXIsProcessTrusted() }

    // Only invoked from the explicit authorization button. No automatic prompts.
    func requestAccessibility() {
        if #unavailable(macOS 27.3) {
            if !accessibilityGranted && !requestedAccess {
                requestedAccess = true
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                return
            }
        }
        let link = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }

    private struct CloseTarget {
        let pid: pid_t
        let app: AXUIElement
        let window: AXUIElement
        let started: TimeInterval
    }

    // Capture the focused window at the start of the press, before showing any HUD.
    func prepareClose() {
        let start = ProcessInfo.processInfo.systemUptime
        pendingClose = .failure(.permission)
        guard accessibilityGranted else { return }
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != getpid(), front.activationPolicy == .regular else {
            pendingClose = .failure(.window)
            return
        }
        if #available(macOS 27.3, *), let bundle = front.bundleIdentifier {
            // 27.3 can grant access to a subset of apps. Scope the check to this one.
            let options = ["AXTrustedCheckOptionTargetBundleIdentifier": bundle] as CFDictionary
            guard AXIsProcessTrustedWithOptions(options) else { return }
        }
        let pid = front.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let window = element(app, kAXFocusedWindowAttribute) else {
            pendingClose = .failure(.window)
            return
        }
        AXUIElementSetMessagingTimeout(window, 0.15)
        pendingClose = .success(CloseTarget(pid: pid, app: app, window: window, started: start))
    }

    func cancelClose() { pendingClose = nil }

    func closeFrontWindow() -> Result<Void, ActionError> {
        guard let prepared = pendingClose else { return .failure(.changed) }
        pendingClose = nil  // A press may issue at most one AXPress, even on timeout.
        let target: CloseTarget
        switch prepared {
        case .success(let captured): target = captured
        case .failure(let error): return .failure(error)
        }
        guard accessibilityGranted else { return .failure(.permission) }
        guard isCurrent(target) else { return .failure(.changed) }
        let window = target.window
        guard attribute(window, kAXRoleAttribute) as? String == kAXWindowRole,
              attribute(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              attribute(window, kAXModalAttribute) as? Bool != true,
              attribute(window, kAXMinimizedAttribute) as? Bool != true,
              let button = element(window, kAXCloseButtonAttribute) else { return .failure(.window) }
        AXUIElementSetMessagingTimeout(button, 0.20)
        var owner: pid_t = 0
        guard AXUIElementGetPid(button, &owner) == .success, owner == target.pid,
              attribute(button, kAXRoleAttribute) as? String == kAXButtonRole,
              attribute(button, kAXEnabledAttribute) as? Bool == true else { return .failure(.window) }
        guard isCurrent(target) else { return .failure(.changed) }
        // The app owns its normal save prompts. No key events, retries or quit fallback.
        switch AXUIElementPerformAction(button, kAXPressAction as CFString) {
        case .success: return .success(())
        case .apiDisabled: return .failure(.permission)
        default: return .failure(.unconfirmed)
        }
    }

    private func isCurrent(_ target: CloseTarget) -> Bool {
        guard ProcessInfo.processInfo.systemUptime - target.started <= 1.8,
              let current = element(target.app, kAXFocusedWindowAttribute),
              CFEqual(current, target.window) else { return false }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid
    }

    private func attribute(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success else { return nil }
        return value
    }

    private func element(_ item: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = attribute(item, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}
