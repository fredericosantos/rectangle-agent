import Cocoa
import QuartzCore

/// Timing for direct resizing and drag restoration.
enum WindowAnimationCurve {
    static let defaultDuration: TimeInterval = 0.24
    static let durationRange: ClosedRange<TimeInterval> = 0.05...0.8
    /// The windowAnimationDuration preference, clamped so a hand-edited value can't stall or skip the animation.
    static var duration: TimeInterval {
        min(max(Double(Defaults.windowAnimationDuration.value), durationRange.lowerBound), durationRange.upperBound)
    }
    /// The windowAnimationEasing preference, resolved when an animation is requested on the main thread.
    static var preferredCurve: (Double) -> CGFloat { Defaults.windowAnimationEasing.value.value(at:) }
    static let unsnapPlaybackRate: Double = 1.2
    static let unsnapDuration: TimeInterval = 0.18 / unsnapPlaybackRate

    static func unsnapValue(at progress: Double) -> CGFloat {
        let t = min(1, max(0, progress))
        // Quintic smoothstep: zero velocity and acceleration at both endpoints.
        return CGFloat(t * t * t * (10 + t * (-15 + 6 * t)))
    }

    static func value(at progress: Double) -> CGFloat {
        let t = min(1, max(0, progress))
        // Cubic deceleration reaches rest without an extended near-stationary tail.
        return CGFloat(t * (3 + t * (t - 3)))
    }

    static func resizeValue(at progress: Double) -> CGFloat {
        let t = min(1, max(0, progress))
        // Start at rest, leaving enough of the tail for screen-edge constraints to settle.
        return CGFloat(t * t * (10 + t * (-20 + t * (15 - 4 * t))))
    }


}

/// Curves for the windowAnimationEasing preference. The raw values are the indices
/// the earlier fork stored, so they must not change.
enum WindowAnimationEasing: Int, CaseIterable {
    case linear, quadratic, cubic, quintic, sine, exponential, back

    func value(at progress: Double) -> CGFloat {
        let t = min(1, max(0, progress)), p = 1 - t
        switch self {
        case .linear: return CGFloat(t)
        case .quadratic: return CGFloat(1 - p * p)
        case .cubic: return WindowAnimationCurve.value(at: t)
        case .quintic: return CGFloat(1 - p * p * p * p * p)
        case .sine: return CGFloat(sin(t * .pi / 2))
        case .exponential: return t >= 1 ? 1 : CGFloat(1 - pow(2, -10 * t))
        case .back:
            // Overshoots the destination by about 5% of the travel, then settles onto it.
            let c = 1.17, q = t - 1
            return CGFloat(1 + (c + 1) * q * q * q + c * q * q)
        }
    }

    var name: String {
        switch self {
        case .linear: return "Linear"
        case .quadratic: return "Quadratic"
        case .cubic: return "Cubic"
        case .quintic: return "Quintic"
        case .sine: return "Sine"
        case .exponential: return "Exponential"
        case .back: return "Back (overshoots)"
        }
    }
}

/// Keyboard retargeting and native drag restoration have distinct motion curves.
enum WindowAnimationProfile {
    case standard, keyboard

    func constraintCorrection(after elapsed: TimeInterval) -> CGFloat {
        min(1, CGFloat(max(0, elapsed)) * 60)
    }
}


/// Shared geometry timing for target-zone previews and window enlargement.
enum WindowPreviewDeceleration {
    static let duration: TimeInterval = 0.20

    static var timingFunction: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.1, 0.9, 0.2, 1)
    }

    static func value(at time: Double) -> CGFloat {
        let x = min(1, max(0, time))
        if x == 0 || x == 1 { return CGFloat(x) }
        func bezier(_ t: Double, _ a: Double, _ b: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
        }
        var lower = 0.0, upper = 1.0
        for _ in 0..<40 {
            let t = (lower + upper) / 2
            if bezier(t, 0.1, 0.2) < x { lower = t } else { upper = t }
        }
        return CGFloat(bezier((lower + upper) / 2, 0.9, 1))
    }

}
