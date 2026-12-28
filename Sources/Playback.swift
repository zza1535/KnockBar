import AppKit

enum SeekMode: Equatable, Sendable {
    case seconds, keys(Int), fixed15

    func amount(_ offset: Double) -> Double {
        guard offset.isFinite else { return 0 }
        let delta = min(120, max(-120, offset))
        guard abs(delta) >= 0.5 else { return 0 }
        let sign = delta > 0 ? 1.0 : -1.0
        switch self {
        case .seconds: return delta.rounded()
        case .fixed15: return sign * 15
        case .keys(let step):
            guard [5,10,15].contains(step) else { return 0 }
            return sign * max(1, (abs(delta) / Double(step)).rounded()) * Double(step)
        }
    }
}

enum SeekResult: Equatable, Sendable {
    case sent, fixed15, failed
}

/// A stroke has one destination and one preview scale. A fallback that
/// actually used a different amount corrects the HUD on acknowledgement.
struct PlaybackTarget: Sendable {
    let timeline: ScriptMediaState?
    var mode: SeekMode = .seconds
    var failure: String = "当前媒体无法跳转"
    let move: @Sendable (Double) -> SeekResult

    func bounded(_ offset: Double) -> Double {
        let offset = mode.amount(offset)
        guard let time = timeline else { return offset }
        return min(time.duration - time.elapsed, max(-time.elapsed, offset))
    }

    static func skip(_ seconds: Double, allowFixed: Bool, deliver: (Double) -> KBDelivery) -> SeekResult {
        switch deliver(seconds) {
        case .accepted: return .sent
        case .rejected:
            guard allowFixed, abs(seconds) != 15, !Task.isCancelled else { return .failed }
            return deliver(SeekMode.fixed15.amount(seconds)) == .accepted ? .fixed15 : .failed
        default: return .failed
        }
    }
}

protocol PlaybackControlling: Sendable {
    func capture(biliStep: Int) async -> PlaybackTarget?
    func commit(_ target: PlaybackTarget, offset: Double) async -> SeekResult
}

// Keep synchronous player queries and command acknowledgements off the UI thread.
actor PlaybackService: PlaybackControlling {
    func capture(biliStep: Int) -> PlaybackTarget? { current(biliStep: biliStep) }

    func current(biliStep: Int = 5, testPID: pid_t? = nil) -> PlaybackTarget? {
        guard !Task.isCancelled else { return nil }
        let session = KBMediaSession.current()
        if let testPID {
            guard let session, session.pid == testPID, session.bundle == "local.knockbar.test.player" else { return nil }
            return relative(session)
        }
        let front = NSWorkspace.shared.frontmostApplication
        let frontID = front?.bundleIdentifier ?? ""
        if let app = front, VideoControls.supports(frontID) {
            let pid = app.processIdentifier
            let same = session?.pid == pid && session?.bundle == frontID ? session : nil
            if frontID == VideoControls.bilibili {
                // A foreground Bilibili window must never redirect a failed
                // lookup to a different app's background audio.
                guard AudioActivity.isPlaying(pid: pid, bundle: frontID) else { return nil }
                if let player = VideoControls.capture(bundle: frontID, pid: pid, session: same, step: biliStep) {
                    return player
                }
                if let same { return relative(same) }
                return nil
            }
            if WebVideo.supports(frontID) {
                switch WebVideo.probe(bundle: frontID, pid: pid) {
                case .ready(let time):
                    return PlaybackTarget(timeline: time) { seconds in
                        guard !Task.isCancelled, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                        else { return .failed }
                        let destination = min(time.duration, max(0, time.elapsed + seconds))
                        switch WebVideo.seek(bundle: frontID, pid: pid, matching: time, to: destination) {
                        case .exact: return .sent
                        case .fixed: return .fixed15
                        case .cancelled: return .failed
                        }
                    }
                case .noVideo:
                    // A valid inspection with no single seekable video is
                    // conclusive. Do not guess at a different browser tab.
                    if same != nil || session == nil || WebVideo.supports(session?.bundle ?? "") { return nil }
                case .unavailable: break
                }
            }
            if AudioActivity.isPlaying(pid: pid, bundle: frontID) {
                if let video = VideoControls.capture(bundle: frontID, pid: pid,
                                                     session: same, step: biliStep) { return video }
                if let same { return relative(same) }
                return nil
            }
        }
        if let session {
            let bundle = session.bundle
            if ScriptPlayback.supports(bundle) { return scripted(bundle, session: session) }
            if bundle == VideoControls.bilibili,
               AudioActivity.isPlaying(pid: session.pid, bundle: bundle), session.isCurrent(),
               let player = VideoControls.capture(bundle: bundle, pid: session.pid, session: session, step: biliStep) {
                return player
            }
            // No page injection or keyboard shortcuts to a background window.
            if let result = relative(session) { return result }
        }
        guard ScriptPlayback.supports(frontID) else { return nil }
        return scripted(frontID, session: nil)
    }

    private func relative(_ session: KBMediaSession) -> PlaybackTarget? {
        let bundle = session.bundle, pid = session.pid
        guard AudioActivity.isPlaying(pid: pid, bundle: bundle), session.isCurrent() else { return nil }
        let video = VideoControls.supports(bundle)
        let hint: String
        if bundle == VideoControls.bilibili {
            hint = VideoControls.authorized(bundle)
                ? "请打开哔哩哔哩播放窗口后重试"
                : "请在「视频进度」中为哔哩哔哩授权辅助功能"
        } else {
            hint = video ? "请在「手势设置 → 视频进度」查看授权方式" : "当前媒体无法跳转"
        }
        return PlaybackTarget(timeline: nil, failure: hint) { seconds in
            PlaybackTarget.skip(seconds, allowFixed: video) { interval in
                guard !Task.isCancelled, AudioActivity.isPlaying(pid: pid, bundle: bundle),
                      session.isCurrent() else { return .uncertain }
                return session.skip(by: interval)
            }
        }
    }

    private func scripted(_ bundle: String, session: KBMediaSession?) -> PlaybackTarget? {
        guard !Task.isCancelled, let time = ScriptPlayback.read(bundle: bundle) else { return nil }
        return PlaybackTarget(timeline: time) { seconds in
            guard !Task.isCancelled else { return .failed }
            if let session {
                guard session.isCurrent() else { return .failed }
            } else if NSWorkspace.shared.frontmostApplication?.bundleIdentifier != bundle {
                return .failed
            }
            let destination = min(time.duration, max(0, time.elapsed + seconds))
            return ScriptPlayback.seek(bundle: bundle, matching: time, to: destination) ? .sent : .failed
        }
    }

    func commit(_ target: PlaybackTarget, offset: Double) -> SeekResult {
        guard !Task.isCancelled, offset.isFinite, offset != 0, abs(offset) <= 120 else { return .failed }
        return target.move(offset)
    }
}
