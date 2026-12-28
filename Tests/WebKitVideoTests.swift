import AppKit
import AVFoundation
import WebKit

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

// No audio track, no files from the user's library. All frames are keyframes.
func makeMovie(_ url: URL) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
        AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 1]
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
        sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    guard writer.canAdd(input) else { throw Failure("H.264 unavailable") }
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? Failure("startWriting") }
    writer.startSession(atSourceTime: .zero)
    var buffer: CVPixelBuffer?
    guard CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess,
          let buffer else { throw Failure("pixel buffer") }
    CVPixelBufferLockBaseAddress(buffer, [])
    memset(CVPixelBufferGetBaseAddress(buffer), 32, CVPixelBufferGetBytesPerRow(buffer) * 180)
    CVPixelBufferUnlockBaseAddress(buffer, [])
    let deadline = ContinuousClock.now.advanced(by: .seconds(8))
    for frame in 0..<240 {
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, ContinuousClock.now < deadline else {
                throw writer.error ?? Failure("encoder timeout")
            }
            try await Task.sleep(for: .milliseconds(4))
        }
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 2))
        else { throw writer.error ?? Failure("video frame") }
    }
    writer.endSession(atSourceTime: CMTime(value: 120, timescale: 1))
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? Failure("finishWriting") }
}

// Feed both browser fixtures the same one-percent samples. Each speed pair
// returns to the same point, leaving room for the limited-range fallback.
struct VideoSwipe: Sendable {
    let units: Int
    let speed: Double
    let expected: Int

    init(_ percent: Int, _ speed: Double, _ seconds: Int) {
        units = percent
        self.speed = speed
        expected = seconds
    }

    static let cases: [VideoSwipe] = [
        .init(10, 1, 6), .init(40, 1, 24), .init(-20, 1, -12), .init(-5, 1, -3),
        .init(25, 0.3, 9), .init(-25, 0.3, -9),
        .init(25, 1, 15), .init(-25, 1, -15),
        .init(25, 2, 27), .init(-25, 2, -27)
    ]

    func seconds() throws -> Double {
        var engine = GestureEngine()
        var travel = 0.0
        for i in 0...abs(units) {
            let frame = PadFrame(time: Double(i) / (100 * speed), count: 1,
                                 x: 0.5 + Double(i * units.signum()) / 100, y: 0.02)
            if case .seek(let delta) = engine.process(frame, settings: .init()) { travel += 60 * delta }
        }
        guard travel.rounded() == Double(expected) else {
            throw Failure("swipe \(units)% at \(speed) widths/s mapped to \(travel), expected \(expected)s")
        }
        return travel.rounded()
    }
}

#if !CHROME_FIXTURE
@MainActor
private final class Fixture: NSObject, WKNavigationDelegate {
    private let web: WKWebView
    private let page: URL
    // Used only as parser metadata. Never send Apple events or target another process.
    private let pid = ProcessInfo.processInfo.processIdentifier
    private let bundle = "com.apple.Safari"

    init(page: URL) {
        self.page = page
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 180), configuration: config)
        super.init()
        web.navigationDelegate = self
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.request.url == page && action.targetFrame?.isMainFrame == true ? .allow : .cancel
    }

    @discardableResult private func js(_ source: String) async throws -> String {
        guard let result = try await web.evaluateJavaScript(source) as? String else {
            throw Failure("unexpected JavaScript result")
        }
        return result
    }

    private func waitForPlayback() async throws {
        for _ in 0..<150 {
            if try await js("String(!v.paused && !v.seeking && v.readyState >= 2 && v.currentTime > 0.05 && v.seekable.length > 0)") == "true" { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        let flags = try await js("String([document.visibilityState, v.error?.message, v.paused, v.readyState, v.duration, v.currentTime])")
        throw Failure("video did not play: \(flags)")
    }

    private func read() async throws -> ScriptMediaState? {
        let token = UUID()
        let result = try await js(WebVideo.readScript(token: token))
        return WebVideo.parse(result, bundle: bundle, pid: pid, token: token)
    }

    private func snapshot() async throws -> ScriptMediaState {
        guard let state = try await read(), abs(state.duration - 120) < 1 else {
            throw Failure("playing local video was not captured")
        }
        return state
    }

    private func seek(_ state: ScriptMediaState, by seconds: Double) async throws -> Bool {
        guard let script = WebVideo.seekScript(bundle: bundle, pid: pid, matching: state, to: state.elapsed + seconds)
        else { throw Failure("seek script unavailable") }
        return try await js(script) == "ok"
    }

    private func position() async throws -> Double {
        guard let t = Double(try await js("String(v.currentTime)")) else { throw Failure("missing time") }
        return t
    }

    private func swipe(_ sample: VideoSwipe) async throws {
        let travel = try sample.seconds()
        let state = try await snapshot()
        guard try await seek(state, by: travel) else {
            throw Failure("swipe \(sample.units)% at \(sample.speed) widths/s rejected")
        }
        try await waitForPlayback()
        let measured = try await position() - state.elapsed
        guard abs(measured - travel) < 0.8 else { throw Failure("expected \(travel), got \(measured)") }
        print("PASS: swipe \(sample.units)% at \(sample.speed) widths/s → \(sample.expected)s, measured \(measured)s in WKWebView")
    }

    func run() async throws {
        // The actual video must intersect the viewport. Never activate the test app.
        let window = NSPanel(contentRect: web.frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.contentView = web
        window.orderFrontRegardless()
        defer { web.stopLoading(); window.orderOut(nil) }
        web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        for _ in 0..<150 {
            if !web.isLoading && web.url == page { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        guard !web.isLoading, web.url == page else { throw Failure("page did not load") }
        try await js("window.v=document.querySelector('video'); v.muted=true; v.play(); 'started'")
        try await waitForPlayback()
        for sample in VideoSwipe.cases { try await swipe(sample) }

        // Expose only a 20s seekable range while retaining the real MP4.
        try await js("Object.defineProperty(v, 'seekable', {configurable:true, value:{length:1, start:()=>0, end:()=>v.currentTime+20}}); 'limited'")
        let limited = try await snapshot()
        guard let limitedScript = WebVideo.seekScript(bundle: bundle, pid: pid, matching: limited, to: limited.elapsed+31),
              try await js(limitedScript) == "fixed" else { throw Failure("15s fallback not used") }
        try await waitForPlayback()
        let fallbackDelta = try await position() - limited.elapsed
        guard abs(fallbackDelta - 15) < 0.8 else { throw Failure("incorrect fallback offset") }
        try await js("delete v.seekable; 'restored'")
        print("PASS: 15s fallback with a limited seekable range")
        let paused = try await snapshot()
        try await js("v.pause(); 'paused'")
        let frozen = try await position()
        guard try await !seek(paused, by: 9), try await read() == nil,
              try await position() == frozen else { throw Failure("paused video was seekable") }
        print("PASS: pause invalidates capture and commit")
        try await js("v.play(); 'resumed'")
        try await waitForPlayback()
        let previous = try await snapshot()
        // The replacement has identical duration and source. Only the element changed.
        try await js("v.pause(); v.replaceWith(v.cloneNode()); window.v=document.querySelector('video'); v.muted=true; v.play(); 'replaced'")
        try await waitForPlayback()
        let start = try await position()
        guard try await !seek(previous, by: 9), try await position() - start < 1 else {
            throw Failure("stale seek reached replacement video")
        }
        _ = try await snapshot()
        try await js("v.pause(); 'done'")
        print("PASS: replacement video rejects the previous gesture")
    }
}

@main
private enum WebKitVideoTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                let page = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
                    .resolvingSymlinksInPath()
                try await makeMovie(page.deletingLastPathComponent().appendingPathComponent("silent.mp4"))
                try await Fixture(page: page).run()
                exit(0)
            } catch {
                print("FAIL: \(error)")
                exit(1)
            }
        }
        app.run()
    }
}
#endif
