import Foundation

// Compare the applied levels, not finger movement. A clamped slider can keep
// receiving input without moving. A jump over several marks gets one tick.
struct HapticSteps {
    private static let interval = 0.060
    private var previous: Double?
    private var mark: Double?
    private var lastTick = -Double.infinity

    var needsBaseline: Bool { previous == nil }

    mutating func finish() {
        previous = nil
        mark = nil
        // Keep the time limit across two gestures in rapid succession.
    }

    mutating func shouldTick(to level: Double, from initial: Double?, at time: Double,
                             spacing: Double = 0.05) -> Bool {
        guard time.isFinite, (0...1).contains(level), spacing > 0 else { return false }
        let old = previous ?? initial
        previous = level
        guard let old, (0...1).contains(old), abs(level - old) > 0.00001,
              time - lastTick >= Self.interval else { return false }

        if let anchor = mark {
            // Preserve fractional travel and a full step of hysteresis when
            // reversing. This also prevents chatter around a single mark.
            let travel = level - anchor
            let steps = floor((abs(travel) + 1e-8) / spacing)
            guard steps >= 1 else { return false }
            mark = anchor + (travel > 0 ? steps : -steps) * spacing
        } else {
            // Give the first successful change an immediate response.
            mark = level
        }
        lastTick = time
        return true
    }
}
