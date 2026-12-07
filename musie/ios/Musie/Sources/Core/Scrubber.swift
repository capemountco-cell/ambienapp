import Foundation

/// Smooth seeking for the click wheel and press-and-hold ⏮ / ⏭.
///
/// Turning the wheel moves a target time on screen at once; the player is told to seek only once,
/// when the wheel stops. Until the player has caught up, its own time reports are ignored, so the
/// bar never snaps back to where the song was.
struct Scrubber {
    /// Where the user is scrubbing to, not yet sent to the player.
    private(set) var target: Double?
    /// Sent to the player, which hasn't reported arriving there yet.
    private(set) var pending: Double?
    private var pendingSince: Date?
    private var lastStep: Date?

    var isScrubbing: Bool { target != nil }

    /// Seconds one wheel step moves: fine when turned slowly, faster when spun.
    static func secondsPerStep(sinceLastStep dt: TimeInterval?) -> Double {
        guard let dt else { return 2 }
        if dt < 0.06 { return 6 }
        if dt < 0.15 { return 4 }
        return 2
    }

    /// Moves the target by wheel steps and returns the time to show.
    mutating func step(_ steps: Int, current: Double, duration: Double, now: Date = Date()) -> Double {
        let per = Self.secondsPerStep(sinceLastStep: lastStep.map { now.timeIntervalSince($0) })
        lastStep = now
        return move(by: Double(steps) * per, current: current, duration: duration)
    }

    /// Moves the target by `seconds` and returns the time to show.
    mutating func move(by seconds: Double, current: Double, duration: Double) -> Double {
        let base = target ?? pending ?? current
        let upper = max(0, duration - 1)
        let t = min(max(0, base + seconds), upper)
        target = t
        return t
    }

    /// The wheel has stopped: returns the time to send to the player, once.
    mutating func commit(now: Date = Date()) -> Double? {
        guard let t = target else { return nil }
        target = nil
        lastStep = nil
        pending = t
        pendingSince = now
        return t
    }

    /// Whether a time the player reports should be shown.
    mutating func accept(reported: Double, now: Date = Date()) -> Bool {
        if target != nil { return false }
        guard let p = pending else { return true }
        let arrived = abs(reported - p) < 2
        let gaveUp = now.timeIntervalSince(pendingSince ?? now) > 3
        if arrived || gaveUp {
            pending = nil
            pendingSince = nil
            return true
        }
        return false
    }

    mutating func reset() {
        self = Scrubber()
    }
}
