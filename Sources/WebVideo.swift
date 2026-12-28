import AppKit
import Carbon

/// Call on the playback worker. A successful inspection with no safe target
/// must not fall through to a command that could affect a different tab.
nonisolated enum WebVideo {
    enum Probe: Sendable {
        case unavailable
        case noVideo
        case ready(ScriptMediaState)
    }

    static func supports(_ bundle: String) -> Bool {
        bundle == "com.apple.Safari" || bundle == "com.google.Chrome"
    }

    static func probe(bundle: String, pid: pid_t) -> Probe {
        let token = UUID()
        guard let response = evaluate(readScript(token: token), bundle: bundle, pid: pid) else {
            return .unavailable
        }
        guard let state = parse(response, bundle: bundle, pid: pid, token: token) else { return .noVideo }
        return .ready(state)
    }

    static func read(bundle: String, pid: pid_t) -> ScriptMediaState? {
        if case let .ready(state) = probe(bundle: bundle, pid: pid) { return state }
        return nil
    }

    enum Result { case exact, fixed, cancelled }
    static func seek(bundle: String, pid: pid_t, matching state: ScriptMediaState, to seconds: Double) -> Result {
        guard let script = seekScript(bundle: bundle, pid: pid, matching: state, to: seconds) else { return .cancelled }
        switch evaluate(script, bundle: bundle, pid: pid) {
        case "ok": return .exact
        case "fixed": return .fixed
        default: return .cancelled
        }
    }

    static func parse(_ response: String, bundle: String, pid: pid_t, token: UUID) -> ScriptMediaState? {
        guard supports(bundle), pid > 1, response.utf8.count <= 128 else { return nil }
        let fields = response.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0] == token.uuidString,
              let elapsed = Double(fields[1]), let duration = Double(fields[2]),
              elapsed.isFinite, duration.isFinite, elapsed >= 0, elapsed < duration,
              duration <= Double(Int32.max) else { return nil }
        return ScriptMediaState(elapsed: elapsed, duration: duration, id: "\(bundle):\(pid):\(token.uuidString)")
    }

    private typealias Descriptor = NSAppleEventDescriptor

    private static func evaluate(_ script: String, bundle: String, pid: pid_t) -> String? {
        guard supports(bundle), !Task.isCancelled, pid > 1,
              let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier == bundle,
              app.isFinishedLaunching, !app.isTerminated else { return nil }
        let safari = bundle == "com.apple.Safari"
        let suite = code(safari ? "sfri" : "CrSu"), command = code(safari ? "dojs" : "ExJa")
        let target = Descriptor(processIdentifier: pid)
        guard let address = target.aeDesc,
              AEDeterminePermissionToAutomateTarget(address, suite, command, false) == noErr,
              let window = object("cwin", form: formAbsolutePosition, key: Descriptor(int32: 1)),
              let tab = object("prop", form: formPropertyID,
                               key: Descriptor(typeCode: code(safari ? "cTab" : "acTa")), of: window)
        else { return nil }
        // The browser resolves the current tab at event delivery. Its own
        // Allow JavaScript from Apple Events switch remains authoritative.
        let event = Descriptor(eventClass: suite, eventID: command, targetDescriptor: target,
                               returnID: AEReturnID(kAutoGenerateReturnID),
                               transactionID: AETransactionID(kAnyTransactionID))
        let source = Descriptor(string: script)
        event.setParam(safari ? source : tab, forKeyword: keyDirectObject)
        event.setParam(safari ? tab : source, forKeyword: code(safari ? "dcnm" : "JvSc"))
        let silent = Descriptor.SendOptions(rawValue: UInt(kAEDoNotPromptForUserConsent))
        guard !Task.isCancelled, !app.isTerminated,
              let reply = try? event.sendEvent(options: [.waitForReply, .neverInteract, silent], timeout: 0.42),
              (reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value ?? 0) == 0 else { return nil }
        return reply.paramDescriptor(forKeyword: keyDirectObject)?.stringValue
    }

    private static func object(_ name: String, form: Int, key: Descriptor, of parent: Descriptor? = nil) -> Descriptor? {
        let record = Descriptor.record()
        record.setDescriptor(Descriptor(typeCode: code(name)), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(Descriptor(enumCode: OSType(form)), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(key, forKeyword: AEKeyword(keyAEKeyData))
        record.setDescriptor(parent ?? .null(), forKeyword: AEKeyword(keyAEContainer))
        return record.coerce(toDescriptorType: typeObjectSpecifier)
    }

    private static func code(_ text: String) -> OSType {
        text.utf8.reduce(0) { $0 << 8 | OSType($1) }
    }

    static func readScript(token: UUID) -> String {
        script(token: token, destination: nil, duration: 0)
    }

    static func seekScript(bundle: String, pid: pid_t, matching state: ScriptMediaState, to seconds: Double) -> String? {
        let prefix = "\(bundle):\(pid):"
        guard supports(bundle), pid > 1, state.id.hasPrefix(prefix),
              let token = UUID(uuidString: String(state.id.dropFirst(prefix.count))),
              state.duration.isFinite, state.duration > 0, state.duration <= Double(Int32.max),
              seconds.isFinite, seconds >= 0, seconds <= state.duration else { return nil }
        return script(token: token, destination: seconds, duration: state.duration)
    }

    // Interpolate only canonical UUIDs and finite numbers. The short-lived
    // property belongs to this exact video object, never a DOM attribute,
    // URL, title, history entry or item in persistent browser storage.
    private static func script(token: UUID, destination: Double?, duration: Double) -> String {
        let expires = Int(Date.now.timeIntervalSince1970 * 1000) + 300
        let target = destination.map { String($0) } ?? "null"
        return """
        (() => {
          "use strict";
          try {
            const key = "\(token.uuidString)", target = \(target), deadline = \(expires);
            if (Date.now() > deadline || document.visibilityState !== "visible") return "";
            const ad = ".ad-showing,.ad-interrupting,.vjs-ad-playing,.jw-flag-ads,.ad-container,.ad-video,"
                     + ".advertisement,[data-ad-playing=true],[data-ad-active=true],[data-ad=true]";
            const visible = element => {
              const win = element.ownerDocument.defaultView;
              const box = element.getBoundingClientRect(), style = win.getComputedStyle(element);
              return !element.closest(ad) && style.visibility === "visible" && Number(style.opacity) > 0 &&
                Math.min(box.right, win.innerWidth) - Math.max(box.left, 0) >= 160 &&
                Math.min(box.bottom, win.innerHeight) - Math.max(box.top, 0) >= 90;
            };
            const frames = [document];
            let video = null;
            for (const doc of frames) {
              for (const frame of doc.querySelectorAll("iframe,frame")) {
                const nested = frame.contentDocument;
                if (!nested) continue;
                if (frames.length >= 64) return "";
                frames.push(nested);
              }
              for (const v of doc.querySelectorAll("video")) {
                if (v.paused || v.ended || v.error) continue;
                if (video) return "";
                video = v;
              }
            }
            if (!video || video.seeking || video.readyState < 2 || !(video.playbackRate > 0) ||
                !video.videoWidth || !video.videoHeight || !visible(video)) return "";
            for (let doc = video.ownerDocument; doc !== document;) {
              const frame = doc.defaultView.frameElement;
              if (!frame || !visible(frame)) return "";
              doc = frame.ownerDocument;
            }
            const time = video.currentTime, length = video.duration, ranges = video.seekable;
            if (!Number.isFinite(length) || !(time >= 0 && time < length)) return "";
            const canSeek = t => {
              for (let i = 0; i < ranges.length; ++i)
                if (ranges.start(i) <= t && t <= ranges.end(i)) return true;
              return false;
            };
            if (!canSeek(time) || Date.now() > deadline) return "";
            if (target !== null) {
              const mark = video[key];
              if (!mark || mark.page !== document || mark.frame !== video.ownerDocument ||
                  performance.now() > mark.expires || Math.abs(length - \(duration)) > 0.25 ||
                  target > length) return "";
              let destination = target;
              if (!canSeek(target)) {
                destination = time + Math.sign(target - mark.time) * 15;
                if (destination < 0 || destination > length || !canSeek(destination)) return "";
              }
              delete video[key];
              video.currentTime = destination;
              return destination === target ? "ok" : "fixed";
            }
            const controller = new AbortController(), options = {signal: controller.signal};
            const clear = () => {
              delete video[key];
              controller.abort();
              clearTimeout(timer);
            };
            const timer = setTimeout(clear, 12000);
            for (const event of ["loadstart","emptied","ended","pause","seeking","error"])
              video.addEventListener(event, clear, options);
            document.addEventListener("visibilitychange", clear, options);
            window.addEventListener("pagehide", clear, options);
            Object.defineProperty(video, key, {configurable: true,
              value: {time, page: document, frame: video.ownerDocument, expires: performance.now() + 12000}});
            return [key, time, length].join(",");
          } catch { return ""; }
        })()
        """
    }
}
