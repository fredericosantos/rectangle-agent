import Cocoa
import QuartzCore

/// A keyboard move follows the duration and curve preferences. A retarget starts a new
/// motion from the window's current frame, without carrying its velocity over.
struct WindowKeyboardMotion {
    struct Sample {
        let frame: CGRect
        let progress: CGFloat
    }

    /// Also drives the settlement and resize-pause corrections, which do carry velocity.
    struct Axis {
        let origin: CGFloat
        let destination: CGFloat
        let initialVelocity: CGFloat
        let brakingDuration: TimeInterval
        let duration: TimeInterval

        init(origin: CGFloat, destination: CGFloat, velocity: CGFloat, duration: TimeInterval,
             maximumDrift: CGFloat = 2) {
            self.origin = origin
            self.destination = destination
            self.duration = duration
            let delta = destination - origin
            let velocity = velocity.isFinite && delta != 0 ? velocity : 0
            if velocity * delta < 0, maximumDrift > 0 {
                initialVelocity = velocity
                brakingDuration = min(0.03, Double(3 * maximumDrift / abs(velocity)))
            } else {
                // A short remaining distance may not accommodate the incoming speed.
                // Prefer a monotonic path to crossing the new destination.
                let limit = 3 * abs(delta) / CGFloat(duration)
                initialVelocity = velocity * delta > 0 ? min(abs(velocity), limit) * (delta < 0 ? -1 : 1) : 0
                brakingDuration = 0
            }
        }

        func sample(at elapsed: TimeInterval) -> (position: CGFloat, velocity: CGFloat) {
            if elapsed >= duration { return (destination, 0) }
            let elapsed = max(0, elapsed)
            if brakingDuration > 0, elapsed < brakingDuration {
                let u = CGFloat(elapsed / brakingDuration)
                let displacement = initialVelocity * CGFloat(brakingDuration) * (u - u * u + u * u * u / 3)
                return (origin + displacement, initialVelocity * (1 - u) * (1 - u))
            }
            let start = origin + initialVelocity * CGFloat(brakingDuration) / 3
            let seconds = CGFloat(duration - brakingDuration)
            let u = CGFloat((elapsed - brakingDuration) / (duration - brakingDuration))
            let velocity = brakingDuration > 0 ? 0 : initialVelocity
            let delta = destination - start
            let position = start + delta * u * u * (3 - 2 * u) + seconds * velocity * u * (1 - u) * (1 - u)
            let derivative = delta * 6 * u * (1 - u) / seconds + velocity * (1 - 4 * u + 3 * u * u)
            return (position, derivative)
        }
    }

    let origin: CGRect
    let destination: CGRect
    let startedAt: TimeInterval
    let duration: TimeInterval
    private let curve: (Double) -> CGFloat

    init(from origin: CGRect, to destination: CGRect, at time: TimeInterval,
         duration: TimeInterval, curve: @escaping (Double) -> CGFloat) {
        self.origin = origin
        self.destination = destination
        startedAt = time
        self.duration = duration
        self.curve = curve
    }

    func sample(at time: TimeInterval) -> Sample {
        let progress = duration > 0 ? min(1, max(0, (time - startedAt) / duration)) : 1
        let eased = curve(progress)
        return Sample(frame: CGRect(x: origin.minX + (destination.minX - origin.minX) * eased,
                                    y: origin.minY + (destination.minY - origin.minY) * eased,
                                    width: origin.width + (destination.width - origin.width) * eased,
                                    height: origin.height + (destination.height - origin.height) * eased),
                      progress: CGFloat(progress))
    }
}
