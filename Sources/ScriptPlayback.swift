import AppKit
import Carbon

struct ScriptMediaState: Sendable {
    let elapsed: Double
    let duration: Double
    let id: String
    fileprivate let captured = ContinuousClock.now
}

/// Fixed Apple event equivalents of each player's scripting dictionary. All
/// descriptors are local to one call on the playback worker. Targeting a PID
/// prevents a player that has quit from being launched by a delayed gesture.
nonisolated enum ScriptPlayback {
    private typealias Descriptor = NSAppleEventDescriptor
    private static let prompt = DispatchSemaphore(value: 1)

    static func supports(_ bundle: String) -> Bool {
        ["com.apple.Music", "com.apple.TV", "com.apple.QuickTimePlayerX",
         "com.spotify.client", "org.videolan.vlc"].contains(bundle)
    }

    static func read(bundle: String) -> ScriptMediaState? {
        Player(bundle: bundle, allowPrompt: true)?.snapshot()?.state
    }

    static func seek(bundle: String, matching state: ScriptMediaState, to seconds: Double) -> Bool {
        guard seconds.isFinite, seconds >= 0, seconds <= state.duration,
              state.captured.duration(to: .now) < .seconds(12),
              let player = Player(bundle: bundle, allowPrompt: false),
              let current = player.snapshot(), current.state.id == state.id,
              abs(current.state.duration - state.duration) < 0.5,
              seconds <= current.state.duration else { return false }
        let value: Descriptor
        if bundle == "org.videolan.vlc" {
            guard seconds <= Double(Int32.max) else { return false }
            value = Descriptor(int32: Int32(seconds))
        } else {
            value = Descriptor(double: seconds)
        }
        return player.send(current.position, value: value) != nil
    }

    private struct Player {
        let bundle: String
        let app: NSRunningApplication
        let target: Descriptor
        let start = ContinuousClock.now

        init?(bundle: String, allowPrompt: Bool) {
            guard ScriptPlayback.supports(bundle) else { return nil }
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
            guard running.count == 1, let app = running.first, !app.isTerminated,
                  app.isFinishedLaunching, app.processIdentifier > 0 else { return nil }
            self.bundle = bundle
            self.app = app
            let pid = app.processIdentifier
            target = Descriptor(processIdentifier: pid)
            guard let address = target.aeDesc else { return nil }
            let status = AEDeterminePermissionToAutomateTarget(address, kAECoreSuite, kAEGetData, false)
            if status == errAEEventWouldRequireUserConsent, allowPrompt,
               prompt.wait(timeout: .now()) == .success {
                // The prompt may outlive the gesture. Never resume it on consent.
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { prompt.signal() }
                    let player = Descriptor(processIdentifier: pid)
                    if NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundle,
                       let address = player.aeDesc {
                        _ = AEDeterminePermissionToAutomateTarget(address, kAECoreSuite, kAEGetData, true)
                    }
                }
            }
            guard status == noErr else { return nil }
        }

        func snapshot() -> (state: ScriptMediaState, position: Descriptor)? {
            let position, length, identity, playing: Descriptor
            let usesPlayerState: Bool
            var pinnedID: String?
            switch bundle {
            case "com.apple.QuickTimePlayerX":
                guard let window = object("cwin", form: formAbsolutePosition, key: Descriptor(int32: 1)),
                      let windowID = property("ID  ", of: window),
                      let id = get(windowID), id.int32Value > 0, let key = id.stringValue,
                      let pinned = object("cwin", form: formUniqueID, key: id),
                      let document = property("docu", of: pinned),
                      let time = property("time", of: document),
                      let duration = property("durn", of: document),
                      let active = property("play", of: document) else { return nil }
                (position, length, identity, playing) = (time, duration, windowID, active)
                usesPlayerState = false
                pinnedID = key
            case "org.videolan.vlc":
                // VLC distributes a legacy script suite. Resolve only the four
                // known property codes from the installed copy's dictionary.
                guard let url = app.bundleURL, let codes = vlcProperties(url),
                      let time = property(codes.time), let duration = property(codes.duration),
                      let path = property(codes.path), let active = property(codes.playing) else { return nil }
                (position, length, identity, playing) = (time, duration, path, active)
                usesPlayerState = false
            default:
                guard let track = property("pTrk"), let time = property("pPos"),
                      let duration = property("pDur", of: track),
                      let item = property(bundle == "com.spotify.client" ? "ID  " : "pPIS", of: track),
                      let active = property("pPlS") else { return nil }
                (position, length, identity, playing) = (time, duration, item, active)
                usesPlayerState = true
            }
            func isPlaying() -> Bool {
                guard let status = get(playing) else { return false }
                return usesPlayerState ? status.enumCodeValue == code("kPSP") : status.booleanValue
            }
            guard isPlaying(), let id = get(identity)?.stringValue,
                  !id.isEmpty, id != "0000000000000000", pinnedID == nil || pinnedID == id,
                  let total = get(length)?.coerce(toDescriptorType: typeIEEE64BitFloatingPoint)?.doubleValue,
                  let elapsed = get(position)?.coerce(toDescriptorType: typeIEEE64BitFloatingPoint)?.doubleValue
            else { return nil }
            let duration = bundle == "com.spotify.client" ? total / 1000 : total
            guard duration.isFinite, elapsed.isFinite, elapsed >= 0, elapsed < duration,
                  isPlaying(), get(identity)?.stringValue == id else { return nil }
            // Keep file paths and track identifiers inside this call.
            let token = "\(bundle):\(app.processIdentifier):\(id.hashValue)"
            return (ScriptMediaState(elapsed: elapsed, duration: duration, id: token), position)
        }

        func send(_ position: Descriptor, value: Descriptor? = nil) -> Descriptor? {
            guard !Task.isCancelled, !app.isTerminated, start.duration(to: .now) < .milliseconds(350) else { return nil }
            let event = Descriptor(eventClass: kAECoreSuite, eventID: value == nil ? kAEGetData : kAESetData,
                                   targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
                                   transactionID: AETransactionID(kAnyTransactionID))
            event.setParam(position, forKeyword: keyDirectObject)
            if let value { event.setParam(value, forKeyword: AEKeyword(keyAEData)) }
            let silent = NSAppleEventDescriptor.SendOptions(rawValue: UInt(kAEDoNotPromptForUserConsent))
            guard let reply = try? event.sendEvent(options: [.waitForReply, .neverInteract, silent], timeout: 0.18),
                  (reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value ?? 0) == 0 else { return nil }
            return reply
        }

        private func get(_ property: Descriptor) -> Descriptor? {
            send(property)?.paramDescriptor(forKeyword: keyDirectObject)
        }

        private func property(_ name: String, of parent: Descriptor? = nil) -> Descriptor? {
            object("prop", form: formPropertyID, key: Descriptor(typeCode: code(name)), of: parent)
        }

        private func object(_ name: String, form: Int, key: Descriptor, of parent: Descriptor? = nil) -> Descriptor? {
            let record = Descriptor.record()
            record.setDescriptor(Descriptor(typeCode: code(name)), forKeyword: AEKeyword(keyAEDesiredClass))
            record.setDescriptor(Descriptor(enumCode: OSType(form)), forKeyword: AEKeyword(keyAEKeyForm))
            record.setDescriptor(key, forKeyword: AEKeyword(keyAEKeyData))
            record.setDescriptor(parent ?? .null(), forKeyword: AEKeyword(keyAEContainer))
            return record.coerce(toDescriptorType: typeObjectSpecifier)
        }

        private func code(_ text: String) -> OSType {
            text.utf8.reduce(0) { $0 << 8 | OSType($1) }
        }

        private func vlcProperties(_ url: URL) -> (time: String, duration: String, path: String, playing: String)? {
            var definition: Unmanaged<CFData>?
            guard url.isFileURL, OSACopyScriptingDefinitionFromURL(url as CFURL, 0, &definition) == noErr,
                  let data = definition?.takeRetainedValue() as Data?,
                  let xml = try? XMLDocument(data: data, options: .nodeLoadExternalEntitiesNever) else { return nil }
            func lookup(_ name: String) -> String? {
                guard let nodes = try? xml.nodes(forXPath: "//property[@name='\(name)']/@code"),
                      nodes.count == 1, let result = nodes.first?.stringValue,
                      result.utf8.count == 4 else { return nil }
                return result
            }
            guard let time = lookup("current time"), let duration = lookup("duration of current item"),
                  let path = lookup("path of current item"), let playing = lookup("playing") else { return nil }
            return (time, duration, path, playing)
        }
    }
}
