import AppKit
import CoreAudio

@main
enum PlaybackTests {
    private static let bundle = "local.knockbar.test.player"

    private static func fail(_ message: String) -> Never {
        print("FAIL: \(message)")
        exit(1)
    }

    // Do not take over a user's Now Playing session. Also check for active
    // audio clients that never publish a Now Playing session, on any output.
    private static func idle() -> Bool {
        guard #available(macOS 14.2, *), KBMediaSession.current() == nil,
              NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty else { return false }
        let system = AudioObjectID(kAudioObjectSystemObject)
        var property = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let stride = UInt32(MemoryLayout<AudioObjectID>.stride)
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr,
              size % stride == 0 else { return false }
        if size == 0 { return true }
        var ids = [AudioObjectID](repeating: 0, count: Int(size / stride))
        let status = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &property, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr, Int(size) == ids.count * Int(stride) else { return false }
        property.mSelector = kAudioProcessPropertyIsRunningOutput
        for id in ids {
            var running: UInt32 = 0
            size = UInt32(MemoryLayout.size(ofValue: running))
            guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &running) == noErr,
                  running == 0 else { return false }
        }
        return true
    }

    private static func lines(_ log: String) -> [Substring] {
        let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
        return text.split(separator: "\n")
    }

    private static func ownsSession(_ pid: pid_t) -> Bool {
        guard let session = KBMediaSession.current(), session.bundle == bundle, session.pid == pid,
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundle else { return false }
        return session.isCurrent()
    }

    static func main() async {
        let args = CommandLine.arguments
        if args.count == 2, args[1] == "--preflight" {
            guard idle() else {
                print("SKIP: media session present or unable to confirm idle audio")
                exit(77)
            }
            return
        }
        guard args.count == 3, let pid = pid_t(args[1]), pid > 1 else { fail("missing fixture PID or log") }
        let log = args[2]
        let player = PlaybackService()
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while !lines(log).contains("READY \(pid)") || !ownsSession(pid) ||
              !AudioActivity.isPlaying(pid: pid, bundle: bundle) {
            guard ContinuousClock.now < deadline else { fail("silent player did not become the active session") }
            try? await Task.sleep(for: .milliseconds(100))
        }
        for (index, offset) in [7.0, -7.0].enumerated() {
            guard ownsSession(pid), let target = await player.current(testPID: pid),
                  ownsSession(pid) else { fail("test session changed before commit") }
            let ok = await player.commit(target, offset: offset)
            guard ok == .sent else { fail("command rejected for \(offset) s") }
            let limit = ContinuousClock.now.advanced(by: .seconds(2))
            while true {
                let positions = lines(log).filter { $0.hasPrefix("POSITION ") }
                if positions.count > index {
                    let values = positions[index].split(separator: " ")
                    guard positions.count == index + 1, values.count == 3,
                          let before = Double(values[1]), let after = Double(values[2]),
                          abs(after - before - offset) < 0.15 else { fail("incorrect movement for \(offset) s") }
                    print("PASS: \(offset) s, AVAudioPlayer \(before) → \(after)")
                    break
                }
                guard ContinuousClock.now < limit else { fail("no measured position change") }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
}
