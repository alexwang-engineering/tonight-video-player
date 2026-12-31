import Foundation

/// Remembers where you were before a big jump, so a slip on the scrubber or a wrong chapter
/// can be taken back. Fed with the playing time; any way of jumping counts.
struct JumpBack {
    static let bigJump = 30.0
    /// Dragging the scrubber is a run of jumps: all within this many seconds count as one.
    static let sameDrag = 3.0
    private(set) var origin: Double?
    private var lastTime: Double?
    private var lastJump = Date.distantPast

    mutating func tick(_ time: Double, now: Date = Date()) {
        defer { lastTime = time }
        // from the first seconds: the video only just opened and carried on from its saved place
        guard let from = lastTime, from >= 5, abs(time - from) >= Self.bigJump else { return }
        if now.timeIntervalSince(lastJump) >= Self.sameDrag { origin = from }
        lastJump = now
    }

    /// Where to go back to; going back again returns to where the jump led.
    mutating func takeBack(from current: Double, now: Date = Date()) -> Double? {
        guard let target = origin else { return nil }
        (origin, lastTime, lastJump) = (current, target, now)
        return target
    }
}
