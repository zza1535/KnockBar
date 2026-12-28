import AppKit
import CoreAudio

nonisolated enum AudioActivity {
    // HAL reports active output I/O, including digital silence. Never create a
    // tap or inspect sample data. The caller must also check playback state.
    static func isPlaying(pid: pid_t, bundle: String) -> Bool {
        guard #available(macOS 14.2, *), pid > 1 || !bundle.isEmpty else { return false }
        for object in processes() {
            guard let running: UInt32 = read(object, kAudioProcessPropertyIsRunningOutput),
                  running == 1,
                  let client: pid_t = read(object, kAudioProcessPropertyPID), client > 1 else { continue }

            if pid > 1 {
                // A known PID takes precedence over another instance of the same app.
                if client == pid || responsiblePID?(client) == pid { return true }
                // Electron and Chrome may assign output to a separate app.
                // Match only their explicit audio/renderer helpers, and only
                // if there is exactly one owner and its PID is our target.
                if (bundle == "com.bilibili.bilibiliPC" || bundle == "com.google.Chrome"),
                   let helper = bundleID(object),
                   [bundle + ".helper", bundle + ".helper.Renderer", bundle + ".helper.renderer"].contains(helper) {
                    let owners = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
                    if owners.count == 1 && owners.first?.processIdentifier == pid { return true }
                }
            } else {
                // WebKit services are shared by Safari and unrelated apps. Never
                // identify their owner by a generic bundle name or a prefix.
                guard !bundle.hasPrefix("com.apple.WebKit.") else { continue }
                if bundleID(object) == bundle { return true }
                if let owner = responsiblePID?(client), owner > 1, owner != client,
                   NSRunningApplication(processIdentifier: owner)?.bundleIdentifier == bundle {
                    return true
                }
            }
        }
        return false
    }

    // XPC helpers may have launchd as their parent. Ask macOS for their
    // responsible application instead. If unavailable, allow only direct matches.
    private typealias ResponsiblePID = @convention(c) (pid_t) -> pid_t
    private static let responsiblePID: ResponsiblePID? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                 "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: ResponsiblePID.self)
    }()

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
              mElement: kAudioObjectPropertyElementMain)
    }

    private static func processes() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var key = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let stride = UInt32(MemoryLayout<AudioObjectID>.stride)
        guard AudioObjectGetPropertyDataSize(system, &key, 0, nil, &size) == noErr,
              size > 0, size % stride == 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size / stride))
        let status = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &key, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr, size % stride == 0, Int(size / stride) <= ids.count else { return [] }
        return Array(ids.prefix(Int(size / stride)))
    }

    private static func read<T: FixedWidthInteger>(_ object: AudioObjectID,
                                                   _ selector: AudioObjectPropertySelector) -> T? {
        var key = address(selector)
        var value: T = 0
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) {
            AudioObjectGetPropertyData(object, &key, 0, nil, &size, $0.baseAddress!)
        }
        return status == noErr && size == MemoryLayout<T>.size ? value : nil
    }

    private static func bundleID(_ object: AudioObjectID) -> String? {
        var key = address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(object, &key, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
