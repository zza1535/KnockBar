import Foundation
import Darwin

private typealias MTDevice = UnsafeRawPointer
private typealias FrameCallback = @convention(c) (MTDevice?, UnsafeRawPointer?, Int32, Double, Int32) -> Void
private typealias Registration = @convention(c) (MTDevice, FrameCallback) -> Void
private typealias Capability = @convention(c) (MTDevice) -> Bool

// Load only the functions required by the observer. No change to system
// pointer tracking, Force Click preferences or haptic response is needed.
private struct MTFunctions {
    let list: @convention(c) () -> Unmanaged<CFArray>?
    let builtIn: Capability
    let force: Capability
    let running: Capability
    let register: Registration
    let unregister: Registration
    let start: @convention(c) (MTDevice, Int32) -> Int32
    let stop: @convention(c) (MTDevice) -> Int32
    let haptics: TrackpadActuator.API?

    init?() {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let library = dlopen(path, RTLD_LOCAL | RTLD_NOW) else { return nil }
        struct MissingSymbol: Error {}
        func load<T>(_ name: String) throws -> T {
            guard let address = dlsym(library, name) else { throw MissingSymbol() }
            return unsafeBitCast(address, to: T.self)
        }
        do {
            list = try load("MTDeviceCreateList")
            builtIn = try load("MTDeviceIsBuiltIn")
            force = try load("MTDeviceSupportsForce")
            running = try load("MTDeviceIsRunning")
            register = try load("MTRegisterContactFrameCallback")
            unregister = try load("MTUnregisterContactFrameCallback")
            start = try load("MTDeviceStart")
            stop = try load("MTDeviceStop")
            haptics = TrackpadActuator.API(library)
        } catch {
            dlclose(library)
            return nil
        }
    }
}

extension PadFrame {
    // The private 64-bit MTTouch layout used by MultitouchSupport (96 bytes,
    // ending in a Float density at offset 92). Copy at most two contacts.
    private static let stride = 96

    private static func readContact(_ bytes: UnsafeRawPointer) -> PadContact? {
        func value(at offset: Int) -> Double {
            Double(bytes.loadUnaligned(fromByteOffset: offset, as: Float.self))
        }
        let x = value(at: 32), y = value(at: 36)
        // A fingertip overlapping the physical edge may extend just outside.
        guard (-0.02...1.02).contains(x), (-0.02...1.02).contains(y) else { return nil }
        return PadContact(
            x: min(1, max(0, x)), y: min(1, max(0, y)), pressure: value(at: 52),
            id: bytes.loadUnaligned(fromByteOffset: 16, as: Int32.self),
            majorAxis: value(at: 60), minorAxis: value(at: 64)
        )
    }

    fileprivate static func continuing(_ bytes: UnsafeRawPointer?, count: Int32) -> Bool {
        guard let bytes, count == 1 || count == 2 else { return false }
        return bytes.loadUnaligned(fromByteOffset: 20, as: Int32.self) == 4 ||
            (count == 2 && bytes.loadUnaligned(fromByteOffset: stride + 20, as: Int32.self) == 4)
    }

    static func decode(_ bytes: UnsafeRawPointer?, count: Int32, time: Double) -> PadFrame {
        let release = PadFrame(time: time, count: 0)
        let invalid = PadFrame(time: time, count: -1)
        if count == 0 { return release }
        guard let bytes, count == 1 || count == 2 else {
            return count > 1 ? PadFrame(time: time, count: Int(count)) : invalid
        }
        var result = release
        for index in 0..<Int(count) {
            let record = bytes.advanced(by: index * stride)
            let stage = record.loadUnaligned(fromByteOffset: 20, as: Int32.self)
            guard (0...7).contains(stage) else { return invalid }
            // Ignore hover and break records. A 2 → 1 transition still blocks
            // the remaining finger until the engine observes a full release.
            guard stage == 3 || stage == 4 else { continue }
            guard let touch = readContact(record), touch.valid else { return invalid }
            if result.count == 0 {
                result = PadFrame(time: time, count: 1, x: touch.x, y: touch.y, pressure: touch.pressure,
                                  id: touch.id, majorAxis: touch.majorAxis, minorAxis: touch.minorAxis)
            } else {
                guard touch.id != result.id else { return invalid }
                result.count = 2
                result.second = touch
            }
        }
        return result
    }
}

private func receiveMTFrame(_ device: MTDevice?, _ bytes: UnsafeRawPointer?, _ count: Int32,
                            _ timestamp: Double, _ number: Int32) {
    let time = ProcessInfo.processInfo.systemUptime
    let frame = PadFrame.decode(bytes, count: count, time: time)
    let continuing = PadFrame.continuing(bytes, count: count)
    let source = UInt(bitPattern: device)
    DispatchQueue.main.async { Touchpad.deliver(frame, source: source, continuing: continuing) }
}

@MainActor
final class Touchpad {
    private static let api = MTFunctions()
    private static weak var active: Touchpad?
    private var devices: CFArray?
    private var current: MTDevice?
    private var actuator: TrackpadActuator?
    private var started = 0.0
    private var newSession = true
    var onFrame: ((PadFrame) -> Void)?

    fileprivate static func deliver(_ frame: PadFrame, source: UInt, continuing: Bool) {
        guard let active, let device = active.current, UInt(bitPattern: device) == source,
              frame.time >= active.started else { return }
        // Reconnecting while a finger is already held down is not a new gesture.
        let inherited = active.newSession && continuing
        active.newSession = false
        if inherited {
            active.onFrame?(PadFrame(time: frame.time, count: -1))
            return
        }
        // A busy UI or a slow accessibility call must not replay old presses.
        if frame.count > 0 && ProcessInfo.processInfo.systemUptime - frame.time > 0.18 {
            active.onFrame?(PadFrame(time: frame.time, count: -1))
            return
        }
        active.onFrame?(frame)
    }

    var running: Bool {
        guard let current, let api = Self.api else { return false }
        return api.running(current)
    }

    var supportsHapticStrength: Bool { actuator?.available == true }

    func playHaptic(_ strength: HapticStrength) {
        guard running else { return }
        if let actuator, actuator.available {
            if actuator.play(strength) { return }
            self.actuator = nil
        }
        TrackpadActuator.fallback()
    }

    func connect() -> String? {
        disconnect()
        guard Self.active == nil else { return "已有触控板监听会话" }
        guard let api = Self.api else { return "当前系统不支持触控板读取接口" }
        var failure = "未找到内置力度触控板"
        guard let list = api.list()?.takeRetainedValue() else { return failure }
        for index in 0..<CFArrayGetCount(list) {
            guard let device = CFArrayGetValueAtIndex(list, index),
                  api.builtIn(device), api.force(device) else { continue }
            api.register(device, receiveMTFrame)
            newSession = true
            started = ProcessInfo.processInfo.systemUptime
            let status = api.start(device, 0)
            if status != 0 {
                api.unregister(device, receiveMTFrame)
                failure = String(format: "触控板连接失败（0x%08X）", status)
                continue
            }
            devices = list
            current = device
            actuator = TrackpadActuator(device: device, api: api.haptics)
            Self.active = self
            return nil
        }
        return failure
    }

    func disconnect() {
        actuator = nil
        if let device = current, let api = Self.api {
            Self.active = nil
            api.unregister(device, receiveMTFrame)
            _ = api.stop(device)
        }
        current = nil
        devices = nil
    }
}
