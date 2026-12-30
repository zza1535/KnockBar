import Foundation

@main
enum GestureTests {
    static func finger(_ t: Double, _ x: Double, _ y: Double, _ pressure: Double = 30,
                       id: Int32 = 1) -> PadFrame {
        PadFrame(time: t, count: 1, x: x, y: y, pressure: pressure, id: id)
    }

    static func lift(_ t: Double) -> PadFrame { PadFrame(time: t, count: 0) }

    static func run(_ frames: [PadFrame], _ settings: GestureSettings = .init()) -> [GestureAction] {
        var engine = GestureEngine()
        return frames.compactMap { engine.process($0, settings: settings) }
    }

    static func hold(_ t: Double = 0, _ x: Double = 0.95, _ y: Double = 0.92,
                     _ pressure: Double = 350) -> [PadFrame] {
        [finger(t, x, y)] + (1...10).map { finger(t + 0.04 * Double($0), x, y, pressure) }
    }

    static func slides() {
        let left = [finger(0, 0.04, 0.55), finger(0.02, 0.04, 0.56),
                    finger(0.04, 0.05, 0.61), finger(0.06, 0.05, 0.612),
                    finger(0.08, 0.05, 0.58)]
        let a = run(left)
        guard a.count == 2, case .brightness(let up) = a[0],
              case .brightness(let down) = a[1] else { fatalError("left edge") }
        precondition(abs(up - 0.06) < 1e-6 && abs(down + 0.03) < 1e-6)
        let right = [finger(0, 0.97, 0.94), finger(0.03, 0.97, 0.89)]
        guard case .volume(let level)? = run(right, .init(sensitivity: 1.5)).first else {
            fatalError("volume slide starting at upper right")
        }
        precondition(abs(level + 0.075) < 1e-6)
        let inside = [finger(0, 0.09, 0.3), finger(0.06, 0.09, 0.38)]
        precondition(run(inside).isEmpty)
        precondition(run(inside, .init(edgeWidth: 0.1)).count == 1)
        precondition(run(left, .init(brightnessEnabled: false)).isEmpty)
        precondition(run(right, .init(volumeEnabled: false)).isEmpty)
        precondition(run([finger(0, 0.01, 0.5), finger(0.015, 0.01, 0.93)]) == [.brightness(0.12)])
        precondition(run([finger(0, 0.97, 0.8), finger(0.05, 0.97, 0.7, 160)]).isEmpty)

        let notSlides = [
            [finger(0, 0.5, 0.4), finger(0.01, 0.02, 0.4), finger(0.1, 0.02, 0.5)],
            [finger(0, 0.01, 0.4), finger(0.01, 0.06, 0.4), finger(0.1, 0.06, 0.5)],
            [finger(0, 0.97, 0.4), finger(0.01, 0.75, 0.6), finger(0.1, 0.97, 0.7)],
            [finger(0, 0.96, 0.4), finger(0.01, 0.96, 0.42), finger(0.1, 0.96, 0.38)]
        ]
        for path in notSlides { precondition(run(path).isEmpty) }
    }

    static func keyboardSlides() {
        func pair(_ t: Double, _ left: Double, _ right: Double, reversed: Bool = false) -> PadFrame {
            let l = PadContact(x: 0.03, y: left, pressure: 30, id: 1)
            let r = PadContact(x: 0.97, y: right, pressure: 30, id: 2)
            let (a, b) = reversed ? (r, l) : (l, r)
            return PadFrame(time: t, count: 2, x: a.x, y: a.y, pressure: a.pressure, id: a.id, second: b)
        }
        let start = pair(0, 0.30, 0.55)
        let rise = pair(0.04, 0.36, 0.59, reversed: true)
        let fall = pair(0.08, 0.33, 0.56)
        let still = pair(0.09, 0.332, 0.562)
        let changes = run([start, rise, fall, still], .init(sensitivity: 1.5))
        guard changes.count == 2, case .keyboard(let up) = changes[0],
              case .keyboard(let down) = changes[1] else { fatalError("two-edge motion") }
        precondition(abs(up - 0.075) < 1e-6 && abs(down + 0.045) < 1e-6)
        precondition(run([start, pair(0.02, 0.05, 0.10)]) == [.keyboard(-0.12)])
        precondition(run([start, rise], .init(keyboardEnabled: false)).isEmpty)

        // Either finger can arrive first, even if both single-edge gestures are disabled.
        for single in [finger(-0.15, 0.03, 0.30), finger(-0.15, 0.97, 0.55, id: 2)] {
            let config = GestureSettings(brightnessEnabled: false, volumeEnabled: false)
            guard case .keyboard? = run([single, start, rise], config).first else {
                fatalError("staggered landing")
            }
        }
        let late = [finger(-0.20, 0.03, 0.30), finger(-0.10, 0.03, 0.30), start, rise]
        precondition(run(late).isEmpty)
        precondition(run([finger(-0.03, 0.03, 0.30, id: 7), start, rise]).isEmpty)
        precondition(run([finger(-0.03, 0.03, 0.30, 150), start, rise]).isEmpty)
        let active = run([finger(-0.08, 0.03, 0.20), finger(-0.05, 0.03, 0.30), start, rise])
        guard active.count == 1, case .brightness = active[0] else { fatalError("changed gesture mid-slide") }

        var ordinary = start
        ordinary.x = 0.43
        ordinary.second?.x = 0.62
        var wide = start
        wide.x = 0.09
        var wideRise = pair(0.04, 0.36, 0.61)
        wideRise.x = 0.09
        precondition(run([wide, wideRise]).isEmpty)
        precondition(run([wide, wideRise], .init(edgeWidth: 0.10)).count == 1)
        precondition(run([ordinary, start, rise]).isEmpty)
        precondition(run([start, pair(0.02, 0.36, 0.49), rise]).isEmpty)
        precondition(run([start, pair(0.02, 0.30, 0.65), rise]).isEmpty)
        precondition(run([start, rise, pair(0.06, 0.42, 0.59)]).count == 1)
        let corner = [pair(0, 0.04, 0.94), pair(0.03, 0.10, 1)] + hold(0.04)
        guard run(corner).count == 1, case .keyboard? = run(corner).first else {
            fatalError("close or playback leaked through two-edge gesture")
        }

        var outside = fall, swapped = fall, pressed = fall, palm = fall, duplicate = fall
        outside.second?.x = 0.83
        swapped.id = 5
        pressed.second?.pressure = 180
        palm.second?.majorAxis = 30
        duplicate.second?.id = 1
        let config = GestureSettings()
        for interruption in [outside, swapped, pressed, palm, duplicate, finger(0.08, 0.03, 0.33),
                             PadFrame(time: 0.08, count: 3), pair(0.30, 0.33, 0.56)] {
            var engine = GestureEngine()
            precondition(engine.process(start, settings: config) == nil && engine.trackingPair)
            precondition(engine.process(rise, settings: config) != nil && engine.trackingPair)
            precondition(engine.process(interruption, settings: config) == nil && !engine.trackingPair)
            precondition(engine.process(finger(0.12, 0.03, 0.50), settings: config) == nil)
            precondition(engine.process(pair(0.14, 0.43, 0.66), settings: config) == nil)
            precondition(engine.process(lift(0.4), settings: config) == nil)
            precondition(engine.process(start, settings: config) == nil && engine.trackingPair)
            precondition(engine.process(rise, settings: config, dragging: true) == nil && !engine.trackingPair)
        }
    }

    static func bottomSlides() {
        let start = finger(0, 0.50, 0.04)
        let stroke = [start, finger(0.02, 0.52, 0.04), finger(0.06, 0.56, 0.05),
                      finger(0.08, 0.561, 0.05), finger(0.10, 0.52, 0.04)]
        let result = run(stroke, .init(sensitivity: 1.5))
        guard result.count == 2, case .seek(let forward) = result[0],
              case .seek(let backward) = result[1] else { fatalError("bottom slide") }
        precondition(abs(forward - 0.09) < 1e-6 && abs(backward + 0.06) < 1e-6)
        precondition(run(stroke, .init(seekEnabled: false)).isEmpty)
        precondition(run([start, finger(0.02, 0.1, 0.04)]) == [.seek(-1)])
        precondition(run([start, finger(0.02, 0.9, 0.04)]) == [.seek(1)])
        let band = [finger(0, 0.6, 0.09), finger(0.05, 0.5, 0.09)]
        precondition(run(band).isEmpty && run(band, .init(edgeWidth: 0.1)).count == 1)

        for (x, sign) in [(0.04, 1.0), (0.96, -1.0)] {
            let corner = finger(0, x, 0.04)
            let horizontal = [corner, finger(0.02, x + sign * 0.04, 0.045),
                              finger(0.04, x, 0.25), finger(0.06, x, 0.33)]
            let vertical = [corner, finger(0.02, x, 0.08),
                            finger(0.04, x + sign * 0.20, 0.04), finger(0.06, 0.5, 0.04)]
            let h = run(horizontal)
            let v = run(vertical)
            guard h.count == 1, case .seek(let dx) = h[0], dx * sign > 0, v.count == 1 else {
                fatalError("corner must lock to first direction")
            }
            switch (sign > 0, v[0]) {
            case (true, .brightness), (false, .volume): break
            default: fatalError("wrong vertical action at lower corner")
            }
            precondition(run(horizontal, .init(seekEnabled: false)).isEmpty)
            precondition(run(vertical, .init(brightnessEnabled: false, volumeEnabled: false)).isEmpty)
            precondition(run([corner, finger(0.02, x + sign * 0.04, 0.08),
                              finger(0.04, x + sign * 0.20, 0.04)]).isEmpty, "diagonal start")
        }

        let rejected = [
            [finger(0, 0.4, 0.40), finger(0.02, 0.41, 0.03), finger(0.04, 0.55, 0.03)],
            [start, finger(0.02, 0.51, 0.02), finger(0.04, 0.49, 0.04)],
            [start, finger(0.02, 0.52, 0.04, 165), finger(0.04, 0.63, 0.04)],
            [start, finger(0.02, 0.51, 0.11), finger(0.04, 0.65, 0.04)],
            [start, PadFrame(time: 0.02, count: 2), finger(0.04, 0.65, 0.04)]
        ]
        for path in rejected { precondition(run(path).isEmpty) }
    }

    static func seekSpeed() {
        func steps(_ frames: [PadFrame], sensitivity: Double = 1) -> [Double] {
            run(frames, .init(sensitivity: sensitivity)).map {
                guard case .seek(let value) = $0, value.isFinite else { fatalError("invalid seek") }
                return value
            }
        }
        func stroke(_ width: Double, speed: Double, samples: Int) -> [PadFrame] {
            (0...samples).map {
                let x = width * Double($0) / Double(samples)
                return finger(104.0 + abs(x) / speed, 0.5 + x, 0.04)
            }
        }
        let curve = [(0.3, 0.6), (0.65, 0.8), (1.0, 1.0), (1.5, 1.4),
                     (2.0, 1.8), (2.5, 2.2), (3.0, 2.5), (20.0, 2.5)]
        for width in [-0.24, 0.24] {
            for samples in [6, 24, 48, 96] {
                for (speed, gain) in curve {
                    let frames = stroke(width, speed: speed, samples: samples)
                    let total = steps(frames).reduce(0, +)
                    precondition(abs(total - width * gain) < 1e-6, "speed or sample rate")
                }
            }
        }
        for percent in [10, 40, -20, -5] {
            let path = stroke(Double(percent) / 100, speed: 1, samples: abs(percent))
            precondition(abs(60 * steps(path).reduce(0, +) - Double(percent) * 0.6) < 1e-6)
        }
        for (setting, multiplier) in [(0.2, 0.5), (0.8, 0.8), (1.5, 1.5), (3.0, 2.0)] {
            let path = stroke(0.24, speed: 2, samples: 24)
            let total = steps(path, sensitivity: setting).reduce(0, +)
            precondition(abs(total - 0.24 * 1.8 * multiplier) < 1e-6, "sensitivity changed speed")
        }

        let first = finger(0, 0.5, 0.04)
        let repeatedTime = [first, finger(0, 0.56, 0.04), finger(0.10, 0.60, 0.04),
                            finger(0.10, 0.64, 0.04), finger(0.15, 0.65, 0.04)]
        precondition(abs(steps(repeatedTime).reduce(0, +) - 0.15) < 1e-6, "duplicate timestamps")
        let fast = [first, finger(0.05, 0.60, 0.04)]
        let idle = (1...20).map { finger(0.05 * Double(1 + $0), $0.isMultiple(of: 2) ? 0.603 : 0.597, 0.04) }
        precondition(steps(fast + idle) == steps(fast), "preview drift while stopped")
        let slowing = steps(fast + [finger(0.10, 0.615, 0.04), finger(0.21, 0.63, 0.04)])
        precondition(slowing.count == 3 && slowing[1] > 0.015 * 0.6 && slowing[1] < 0.015 * 1.8)
        precondition(slowing[2] > 0 && slowing[2] < slowing[1], "deceleration must not undo travel")
        let back = [finger(0.16, 0.56, 0.04), finger(0.28, 0.505, 0.04), finger(0.30, 0.50, 0.04)]
        let undo = steps(fast + back, sensitivity: 1.7)
        precondition(undo.count == 4 && undo.dropFirst().allSatisfy { $0 < 0 })
        precondition(abs(undo.reduce(0, +)) < 1e-9, "must cancel even below the noise threshold")
        let crossed = fast + [finger(0.09, 0.48, 0.04)]
        precondition(steps(crossed).reduce(0, +) < 0)
        precondition(abs(steps(crossed + [finger(0.14, 0.5, 0.04)]).reduce(0, +)) < 1e-9)
        let resumed = fast + [lift(0.07)] + stroke(-0.24, speed: 0.3, samples: 24)
        precondition(abs(steps(resumed).reduce(0, +) - (0.18 - 0.144)) < 1e-6, "speed carried over")
    }

    static func seekLifecycle() {
        let settings = GestureSettings()
        let start = finger(0, 0.40, 0.04)
        let motion = finger(0.04, 0.46, 0.04)
        var engine = GestureEngine()
        func process(_ frame: PadFrame, dragging: Bool = false) -> GestureAction? {
            engine.process(frame, settings: settings, dragging: dragging)
        }
        precondition(process(start, dragging: true) == nil && process(motion) == nil && !engine.seeking)
        let interruptions = [
            finger(0.06, 0.53, 0.14), finger(0.06, 0.53, 0.04, 170),
            PadFrame(time: 0.06, count: 2), finger(0.06, 0.53, 0.04, id: 2),
            finger(0.32, 0.53, 0.04), PadFrame(time: 0.06, count: -1)
        ]
        for interrupt in interruptions {
            engine.reset()
            precondition(process(start) == nil && !engine.seeking)
            precondition(process(motion) != nil && engine.seeking)
            precondition(process(finger(0.05, 0.461, 0.04)) == nil && engine.seeking)
            precondition(process(interrupt) == nil && !engine.seeking)
            precondition(process(finger(interrupt.time + 0.04, 0.3, 0.04)) == nil && !engine.seeking)
            precondition(process(lift(0.4)) == nil)
            precondition(process(finger(0.5, 0.3, 0.04)) == nil)
            precondition(process(finger(0.6, 0.4, 0.04)) != nil && engine.seeking)
            precondition(process(lift(0.65)) == nil && !engine.seeking)
        }
        _ = process(start)
        _ = process(motion)
        precondition(process(finger(0.08, 0.53, 0.04), dragging: true) == nil && !engine.seeking)
        precondition(process(finger(0.10, 0.60, 0.04)) == nil)
        engine.reset()
        _ = process(start)
        _ = process(motion)
        precondition(engine.process(finger(0.08, 0.53, 0.04), settings: .init(seekEnabled: false)) == nil)
        precondition(!engine.seeking)
    }

    static func pressing() {
        let normal = hold()
        precondition(run(normal) == [.close])
        precondition(run(Array(normal.prefix(8))).isEmpty, "has not held long enough")
        precondition(run(normal, .init(closeEnabled: false)).isEmpty)
        precondition(run(normal, .init(closePressure: 380)).isEmpty)
        precondition(run(hold(0, 0.92, 0.9, 140)).isEmpty)
        precondition(run(hold(0, 0.95, 0.16)).isEmpty)
        precondition(run(hold(0, 0.1, 0.95)).isEmpty)
        precondition(run([finger(-0.01, 0.8, 0.92)] + normal).isEmpty)
        precondition(run([finger(-0.01, 0.95, 0.7, 145)] + normal).isEmpty)
        var drift = normal
        drift[3].x = 0.90
        precondition(run(drift).isEmpty, "leaving the anchor must disarm")
        var interrupted = normal
        interrupted[5].pressure = 120
        precondition(run(interrupted).isEmpty, "time above threshold must be continuous")
        let longPress = normal + hold(0.45) + hold(0.9) + hold(1.35)
        precondition(run(longPress) == [.close], "one action until release")
        let repeated = normal + [lift(0.42)] + hold(0.45) + [lift(0.91)] + hold(1.4)
        precondition(run(repeated) == [.close, .close], "cooldown after release")
    }

    static func safety() {
        let unsafe = [
            PadFrame(time: 0.12, count: -1), PadFrame(time: 0.12, count: 2),
            PadFrame(time: 0.12, count: 1, x: 0.96, y: 0.92, pressure: 380, majorAxis: 32),
            PadFrame(time: 0.12, count: 1, x: 0.96, y: 0.92, pressure: 380, minorAxis: 25),
            finger(0.12, 0.95, 0.92, 300, id: 2), finger(0.12, .nan, 0.92),
            finger(0.12, 0.95, 0.92, .infinity), finger(0.12, 0.95, 0.92, -1),
            finger(0.12, 0.95, 0.92, 20000), finger(0.9, 0.95, 0.92, 400),
            finger(0.02, 0.95, 0.92, 300), finger(.nan, 0.95, 0.92, 300)
        ]
        for anomaly in unsafe {
            var frames = hold()
            frames[3] = anomaly
            let interrupted = frames + hold(0.45)
            precondition(run(interrupted).isEmpty, "unexpected action after invalid touch")
            precondition(run(interrupted + [lift(0.9)] + hold(1)) == [.close])
        }
        var engine = GestureEngine()
        let config = GestureSettings()
        _ = engine.process(finger(0, 0.01, 0.2), settings: config)
        precondition(engine.process(finger(0.03, 0.01, 0.3), settings: .init(sensitivity: 2)) == nil)
        precondition(engine.process(finger(0.06, 0.01, 0.4), settings: config) == nil)
        engine.reset()
        for frame in hold().prefix(7) { precondition(engine.process(frame, settings: config) == nil) }
        engine.reset()
        for frame in hold().suffix(4) { precondition(engine.process(frame, settings: config) == nil) }
    }

    #if TEST_FRAME_DECODER
    static func decoding() {
        let raw = UnsafeMutableRawPointer.allocate(byteCount: 192, alignment: 8)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: 192)
        func decode() -> PadFrame { .decode(raw, count: 1, time: 1) }
        raw.storeBytes(of: Int32(125), toByteOffset: 16, as: Int32.self)
        raw.storeBytes(of: Float(0.9375), toByteOffset: 32, as: Float.self)
        raw.storeBytes(of: Float(0.875), toByteOffset: 36, as: Float.self)
        raw.storeBytes(of: Float(312), toByteOffset: 52, as: Float.self)
        raw.storeBytes(of: Float(11), toByteOffset: 60, as: Float.self)
        raw.storeBytes(of: Float(8), toByteOffset: 64, as: Float.self)
        for state in Int32(0)...8 {
            raw.storeBytes(of: state, toByteOffset: 20, as: Int32.self)
            if state == 3 || state == 4 {
                precondition(decode() == PadFrame(time: 1, count: 1, x: 0.9375, y: 0.875,
                                                  pressure: 312, id: 125, majorAxis: 11, minorAxis: 8))
            } else {
                precondition(decode().count == (state == 8 ? -1 : 0))
            }
        }
        raw.storeBytes(of: Int32(4), toByteOffset: 20, as: Int32.self)
        raw.storeBytes(of: Float.nan, toByteOffset: 52, as: Float.self)
        precondition(decode().count == -1)
        raw.storeBytes(of: Float(22), toByteOffset: 52, as: Float.self)
        let second = raw.advanced(by: 96)
        second.storeBytes(of: Int32(126), toByteOffset: 16, as: Int32.self)
        second.storeBytes(of: Int32(3), toByteOffset: 20, as: Int32.self)
        second.storeBytes(of: Float(0.03125), toByteOffset: 32, as: Float.self)
        second.storeBytes(of: Float(0.25), toByteOffset: 36, as: Float.self)
        second.storeBytes(of: Float(18), toByteOffset: 52, as: Float.self)
        func both() -> PadFrame { .decode(raw, count: 2, time: 2) }
        let frame = both()
        precondition(frame.isPair && !frame.isFinger && frame.id == 125 && frame.pressure == 22)
        precondition(frame.second == PadContact(x: 0.03125, y: 0.25, pressure: 18, id: 126))
        raw.storeBytes(of: Int32(5), toByteOffset: 20, as: Int32.self)
        precondition(both().isFinger && both().id == 126)
        second.storeBytes(of: Int32(5), toByteOffset: 20, as: Int32.self)
        precondition(both().count == 0)
        second.storeBytes(of: Int32(4), toByteOffset: 20, as: Int32.self)
        second.storeBytes(of: Float.nan, toByteOffset: 52, as: Float.self)
        precondition(both().count == -1)
        for count in Int32(-1)...3 {
            let frame = PadFrame.decode(nil, count: count, time: 1)
            precondition(frame.count == (count == 1 ? -1 : Int(count)))
        }
    }
    #endif

    static func main() {
        slides()
        keyboardSlides()
        bottomSlides()
        seekSpeed()
        seekLifecycle()
        pressing()
        safety()
        #if TEST_FRAME_DECODER
        decoding()
        print("Synthetic multitouch frame tests passed")
        #endif
        print("Gesture recognition and cancellation tests passed")
    }
}
