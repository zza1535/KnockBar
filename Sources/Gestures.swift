import Foundation

struct GestureSettings: Equatable, Sendable {
    var brightnessEnabled = true
    var volumeEnabled = true
    var closeEnabled = true
    var seekEnabled = true
    var keyboardEnabled = true
    var edgeWidth = 0.07
    var sensitivity = 1.0
    var closePressure = 280.0
}

enum GestureAction: Equatable, Sendable {
    case brightness(Double)
    case volume(Double)
    case keyboard(Double)
    case seek(Double)
    case close
}

// Coordinates run from 0 to 1, with (0, 0) at the lower left.
struct PadContact: Equatable, Sendable {
    var x: Double
    var y: Double
    var pressure = 0.0
    var id: Int32
    var majorAxis = 0.0
    var minorAxis = 0.0

    var valid: Bool {
        (0...1).contains(x) && (0...1).contains(y) &&
        (0...9999).contains(pressure) &&
        (0...26).contains(majorAxis) && (0...20).contains(minorAxis)
    }
}

// A count of zero is a release. Invalid frames use -1 so they cannot rearm a gesture.
struct PadFrame: Equatable, Sendable {
    var time: Double
    var count: Int
    var x = 0.0
    var y = 0.0
    var pressure = 0.0
    var id: Int32 = 1
    var majorAxis = 0.0
    var minorAxis = 0.0
    var second: PadContact?

    private var first: PadContact {
        PadContact(x: x, y: y, pressure: pressure, id: id, majorAxis: majorAxis, minorAxis: minorAxis)
    }

    var isFinger: Bool { count == 1 && second == nil && time.isFinite && first.valid }
    var isPair: Bool { pair != nil }

    // The driver's contact order can change within a stroke.
    fileprivate var pair: (left: PadContact, right: PadContact)? {
        guard count == 2, let second, second.id != id, time.isFinite,
              first.valid, second.valid else { return nil }
        return x < second.x ? (first, second) : (second, first)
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
    private var lastRightPosition = 0.0
    private var canPair = false
    private var canClose = false
    private var heldSince: Double?
    private var closeLockUntil = -Double.infinity

    var seeking: Bool { state == .tracking && sliding && bottom }
    var trackingPair: Bool { state == .tracking && start.count == 2 }

    mutating func reset() {
        self = GestureEngine()
    }

    private static func inCorner(_ frame: PadFrame) -> Bool {
        frame.x >= 1 - cornerWidth && frame.y >= 1 - cornerHeight
    }

    // Admit the second finger only near the beginning of an uncommitted side
    // stroke. Neither a partial lift nor an invalid pair can become a new slide.
    private mutating func keyboard(_ frame: PadFrame, width: Double, sensitivity: Double,
                                   dragging: Bool) -> GestureAction? {
        guard settings.keyboardEnabled, !dragging, let (left, right) = frame.pair,
              left.pressure < 130, right.pressure < 130 else { state = .blocked; return nil }
        if !trackingPair {
            guard left.x <= width, right.x >= 1 - width,
                  state == .ready || (canPair && !sliding && frame.time - start.time <= 0.18 &&
                       start.id == (start.x <= width ? left.id : right.id))
            else { state = .blocked; return nil }
            start = frame
            lastPosition = left.y
            lastRightPosition = right.y
            state = .tracking
            bottom = false
            canClose = false
            return nil
        }
        guard let (originalLeft, originalRight) = start.pair,
              left.id == originalLeft.id, right.id == originalRight.id,
              left.x <= width + 0.03, right.x >= 1 - width - 0.03
        else { state = .blocked; return nil }

        let l = left.y - lastPosition, r = right.y - lastRightPosition
        let smaller = min(abs(l), abs(r)), larger = max(abs(l), abs(r))
        // Reject opposing motion and a moving finger with the other resting.
        // Allow small differences in start time and sensor noise.
        if (l * r < 0 && smaller >= 0.012) || larger > max(0.075, 3 * smaller) {
            state = .blocked
            return nil
        }
        if !sliding {
            let leftX = abs(left.x - originalLeft.x), rightX = abs(right.x - originalRight.x)
            if (leftX > 0.023 && leftX * 1.8 > abs(l)) || (rightX > 0.023 && rightX * 1.8 > abs(r)) {
                state = .blocked
                return nil
            }
            guard smaller >= 0.037, abs(l) >= leftX * 1.8, abs(r) >= rightX * 1.8 else { return nil }
            sliding = true
        }
        guard l * r > 0, smaller * sensitivity >= 0.0075 else { return nil }
        lastPosition = left.y
        lastRightPosition = right.y
        // Average the two deltas so the same vertical distance gives the same
        // level change as a one-finger slide.
        return .keyboard(min(0.12, max(-0.12, (l + r) * 0.5 * sensitivity)))
    }

    mutating func process(_ frame: PadFrame, settings config: GestureSettings,
                          dragging: Bool = false) -> GestureAction? {
        if frame.count == 0 {
            let lock = closeLockUntil
            reset()
            closeLockUntil = lock
            return nil
        }
        guard state != .blocked else { return nil }
        let width = min(0.15, max(0.04, config.edgeWidth))
        let sensitivity = min(2, max(0.5, config.sensitivity))
        if state == .ready {
            settings = config
        } else if settings != config || !(0...0.18).contains(frame.time - lastTime) {
            state = .blocked
            return nil
        }
        lastTime = frame.time
        if frame.count == 2 {
            return keyboard(frame, width: width, sensitivity: sensitivity, dragging: dragging)
        }
        guard frame.isFinger, !trackingPair else { state = .blocked; return nil }

        if state == .ready {
            start = frame
            canPair = config.keyboardEnabled && (frame.x <= width || frame.x >= 1 - width)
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
        guard frame.id == start.id else { state = .blocked; return nil }
        let dx = abs(frame.x - start.x)
        let dy = abs(frame.y - start.y)
        if dx > 0.023 || dy >= 0.037 || frame.time - start.time > 0.18 { canPair = false }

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
            canPair = false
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
            if !canClose && !canPair { state = .blocked }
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

        if bottom { return seekMotion.move(from: start, to: frame, sensitivity: sensitivity) }
        let delta = (frame.y - lastPosition) * sensitivity
        guard abs(delta) >= 0.0075 else { return nil }
        lastPosition = frame.y
        let bounded = min(0.12, max(-0.12, delta))
        return side == .left ? .brightness(bounded) : .volume(bounded)
    }
}
