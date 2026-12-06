import CoreGraphics
import Foundation

/// The parts of the click wheel a touch can land on.
enum WheelZone: Equatable {
    case menu, next, previous, playPause, center, outside
}

enum WheelMath {
    /// Angle of `point` around `center` in degrees: 0 is 12 o'clock, growing clockwise, in 0..<360.
    static func angle(of point: CGPoint, center: CGPoint) -> Double {
        let dx = Double(point.x - center.x)
        let dy = Double(point.y - center.y)
        var degrees = atan2(dx, -dy) * 180 / .pi
        if degrees < 0 { degrees += 360 }
        if degrees >= 360 { degrees -= 360 }
        return degrees
    }

    /// Shortest signed rotation from `a` to `b`, in -180...180. Positive is clockwise.
    static func delta(from a: Double, to b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    static func distance(_ point: CGPoint, _ center: CGPoint) -> Double {
        hypot(Double(point.x - center.x), Double(point.y - center.y))
    }

    /// Which button a tap at `point` means. The ring is split into four 90° quadrants.
    static func zone(of point: CGPoint, center: CGPoint, outerRadius: Double, innerRadius: Double) -> WheelZone {
        let r = distance(point, center)
        if r <= innerRadius { return .center }
        if r > outerRadius { return .outside }
        let a = angle(of: point, center: center)
        switch a {
        case 45..<135: return .next
        case 135..<225: return .playPause
        case 225..<315: return .previous
        default: return .menu
        }
    }
}

/// Turns continuous rotation into whole scroll steps, carrying the remainder between drags events.
struct StepAccumulator {
    let degreesPerStep: Double
    private(set) var residual: Double = 0

    init(degreesPerStep: Double = 18) {
        self.degreesPerStep = degreesPerStep
    }

    /// Adds rotation in degrees (clockwise positive) and returns the whole steps completed.
    mutating func add(_ degrees: Double) -> Int {
        residual += degrees
        let steps = Int(residual / degreesPerStep)
        residual -= Double(steps) * degreesPerStep
        return steps
    }

    mutating func reset() {
        residual = 0
    }
}
