import Foundation

@main
enum HapticsTests {
    static func main() {
        var steps = HapticSteps()
        func tick(_ time: Double, _ level: Double, from initial: Double? = nil) -> Bool {
            steps.shouldTick(to: level, from: initial, at: time)
        }

        precondition(steps.needsBaseline)
        precondition(tick(0, 0.54, from: 0.50), "first applied change should tick")
        precondition(!steps.needsBaseline)
        precondition(!tick(0.08, 0.56))
        precondition(!tick(0.16, 0.589))
        precondition(tick(0.24, 0.59))
        precondition(!tick(0.32, 0.588))
        precondition(!tick(0.40, 0.591), "small oscillations must not chatter")
        precondition(tick(0.48, 0.54), "a full reverse step should tick")
        precondition(tick(0.56, 0.47))
        precondition(tick(0.64, 0.44), "retain the previous partial step")

        precondition(!tick(0.69, 0.21), "fast changes are rate limited")
        precondition(!tick(0.80, 0.21), "no delayed tick while stationary")
        precondition(tick(0.81, 0.20))
        precondition(!tick(0.83, 0.32))
        precondition(tick(0.875, 0.33), "65 ms is sufficient")
        steps.finish()
        precondition(steps.needsBaseline)
        precondition(!tick(0.90, 0.72, from: 0.65), "short cooldown also applies between strokes")
        precondition(tick(1.00, 0.73))

        steps.finish()
        precondition(!tick(1.10, 1, from: 1))
        precondition(!tick(1.20, 1))
        precondition(tick(1.30, 0.99), "first movement away from an endpoint")
        steps.finish()
        precondition(!tick(1.40, 0, from: 0))
        precondition(!tick(1.50, 0))
        precondition(tick(1.60, 0.04))
        steps.finish()
        precondition(!tick(1.70, 0.02, from: Double(Float(0.02))), "display minimum rounding")
        precondition(!tick(1.80, .nan))
        precondition(!tick(1.90, 1.5))
        precondition(!tick(.infinity, 0.28))
        precondition(tick(2.0, 0.08))

        steps.finish()
        precondition(!tick(3, 0.48), "do not guess if the initial query failed")
        precondition(tick(3.1, 0.52))
        print("Haptic steps, bounds, cooldown, direction changes and reset passed")
    }
}
