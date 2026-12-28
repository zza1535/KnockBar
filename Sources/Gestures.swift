import Foundation

struct GestureSettings: Equatable, Sendable {
    var brightnessEnabled = true
    var volumeEnabled = true
    var closeEnabled = true
    var seekEnabled = true
    var edgeWidth = 0.07
    var sensitivity = 1.0
    var closePressure = 280.0
}

enum GestureAction: Equatable, Sendable {
    case brightness(Double)
    case volume(Double)
    case seek(Double)
    case close
}

// Coordinates run from 0 to 1, with (0, 0) at the lower left. A count of
// zero is a release. Invalid frames use -1 so they cannot rearm a gesture.
struct PadFrame: Equatable, Sendable {
    var time: Double
    var count: Int
    var x = 0.0
    var y = 0.0
    var pressure = 0.0
    var id: Int32 = 1
    var majorAxis = 0.0
    var minorAxis = 0.0

    var isFinger: Bool {
        count == 1 && time.isFinite &&
        (0...1).contains(x) && (0...1).contains(y) &&
        (0...9999).contains(pressure) &&
        (0...26).contains(majorAxis) && (0...20).contains(minorAxis)
    }
}

private struct SeekMotion {
    private var time: Double?
    private var distance = 0.0
    private var offset = 0.0
    private var speed: Double?

    mutating func move(from start: PadFrame, to frame: PadFrame, sensitivity: Double) -> GestureAction? {
        // Measure in pad widths before applying sensitivity. Count the travel
        // and time before recognition, and accumulate sub-threshold samples.
        let x = frame.x - start.x
        if abs(x) < 0.004 {
            guard distance != 0 else { return nil }
            let undo = -offset * sensitivity
            self = SeekMotion()
            time = frame.time
            return .seek(undo)
        }
        let step = x - distance
        let dt = frame.time - (time ?? start.time)
        guard abs(step) >= 0.0075 - 1e-12, dt > 0 else { return nil }

        // A 50 ms exponential average has the same time scale at different
        // report rates. Limit spikes before filtering so they decay promptly.
        let sample = min(3, abs(step) / dt)
        let velocity = speed.map { sample + ($0 - sample) * exp(-dt / 0.05) } ?? sample
        let slope = velocity < 1 ? 4.0 / 7.0 : 0.8
        let gain = min(2.5, 1 + (velocity - 1) * slope)

        // Apply acceleration only to new travel. Moving back unwinds the
        // previous gain proportionally, even when the return speed differs.
        let previous = offset
        if x * distance <= 0 {
            offset = x * gain
        } else if abs(x) < abs(distance) {
            offset *= x / distance
        } else {
            offset += step * gain
        }
        speed = velocity
        distance = x
        time = frame.time
        return .seek((offset - previous) * sensitivity)
    }
}

struct GestureEngine {
    static let cornerWidth = 0.12
    static let cornerHeight = 0.18
    static let holdDuration = 0.25

    private enum Edge { case left, right }
    private enum State { case ready, tracking, blocked }
    private var state = State.ready
    private var start = PadFrame(time: 0, count: 0)
    private var settings = GestureSettings()
    private var lastTime = 0.0
    // A lower corner can start out eligible for both axes. Once a slide
    // starts, only its selected edge survives for the rest of the contact.
    private var side: Edge?
    private var bottom = false
    private var seekMotion = SeekMotion()
    private var sliding = false
    private var lastPosition = 0.0
    private var canClose = false
    private var heldSince: Double?
    private var closeLockUntil = -Double.infinity

    var seeking: Bool { state == .tracking && sliding && bottom }

    mutating func reset() {
        self = GestureEngine()
    }

    private static func inCorner(_ frame: PadFrame) -> Bool {
        frame.x >= 1 - cornerWidth && frame.y >= 1 - cornerHeight
    }

    // A gesture may only begin on its own edge. Leaving the strip or adding
    // a second finger locks out all actions for the rest of this contact.
    mutating func process(_ frame: PadFrame, settings config: GestureSettings,
                          dragging: Bool = false) -> GestureAction? {
        if frame.count == 0 {
            let lock = closeLockUntil
            reset()
            closeLockUntil = lock
            return nil
        }
        guard state != .blocked else { return nil }
        guard frame.isFinger else { state = .blocked; return nil }
        let width = min(0.15, max(0.04, config.edgeWidth))

        if state == .ready {
            start = frame
            lastTime = frame.time
            settings = config
            if config.brightnessEnabled && frame.x <= width {
                side = .left
            } else if config.volumeEnabled && frame.x >= 1 - width {
                side = .right
            }
            bottom = config.seekEnabled && frame.y <= width
            canClose = config.closeEnabled && Self.inCorner(frame) &&
                       frame.time >= closeLockUntil && (180...500).contains(config.closePressure)
            state = .tracking
        }
        guard settings == config, frame.id == start.id,
              (0...0.18).contains(frame.time - lastTime)
        else { state = .blocked; return nil }
        lastTime = frame.time
        let dx = abs(frame.x - start.x)
        let dy = abs(frame.y - start.y)

        // A short vertical stroke at the top of the right strip should still
        // work for volume. Movement permanently disqualifies a close press.
        if canClose {
            if !Self.inCorner(frame) || dx > 0.021 || dy > 0.031 {
                canClose = false
            } else if frame.pressure >= config.closePressure {
                side = nil
                if let heldSince {
                    if frame.time - heldSince >= Self.holdDuration {
                        state = .blocked
                        closeLockUntil = frame.time + 0.85
                        return .close
                    }
                } else {
                    heldSince = frame.time
                }
            } else {
                heldSince = nil
            }
        }

        // Permanently disqualify a slide on a click or an ongoing drag.
        // A corner close press is still handled independently above.
        if dragging || frame.pressure >= 130 {
            side = nil
            bottom = false
        }
        if let side {
            let distance = side == .left ? frame.x : 1 - frame.x
            if distance > width + 0.03 || (!sliding && dx > 0.023 && dx * 1.8 > dy) {
                self.side = nil
            }
        }
        if frame.y > width + 0.03 || (!sliding && dy > 0.023 && dy * 1.8 > dx) {
            bottom = false
        }
        guard side != nil || bottom else {
            if !canClose { state = .blocked }
            return nil
        }
        if !sliding {
            if bottom && dx >= 0.037 && dx >= dy * 1.8 {
                side = nil
            } else if side != nil && dy >= 0.037 && dy >= dx * 1.8 {
                bottom = false
                lastPosition = start.y
            } else {
                return nil
            }
            sliding = true
            canClose = false
        }

        let sensitivity = min(2, max(0.5, config.sensitivity))
        if bottom { return seekMotion.move(from: start, to: frame, sensitivity: sensitivity) }
        let delta = (frame.y - lastPosition) * sensitivity
        guard abs(delta) >= 0.0075 else { return nil }
        lastPosition = frame.y
        let bounded = min(0.12, max(-0.12, delta))
        return side == .left ? .brightness(bounded) : .volume(bounded)
    }
}
