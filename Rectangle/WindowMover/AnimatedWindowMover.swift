//
//  AnimatedWindowMover.swift
//  Rectangle
//
//  Created for window animation feature
//

import Cocoa

/// Paints the intermediate frames of a window move before the authoritative move happens.
///
/// Deliberately *not* a `WindowMover`. The mover chain is synchronous, and `WindowManager` reads
/// the live window frame immediately after running it — for undo history, the cursor warp, and the
/// clamped cross-display check. An asynchronous mover in that chain reports the pre-move frame to
/// all three. So this only animates; `WindowManager` runs the chain in `completion`.
///
/// Each frame is one Accessibility write: an IPC into the owning app, which re-lays-out its
/// content. The animation is only ever as smooth as that app is responsive.
class AnimatedWindowMover {

    static let shared = AnimatedWindowMover()

    private static let fallbackFramesPerSecond = 60.0

    private static let screenDetection = ScreenDetection()

    /// Keyed by `AccessibilityElement`, which hashes on the wrapped `AXUIElement`.
    /// `ObjectIdentifier` does not work: `getFrontWindowElement()` builds a fresh wrapper per
    /// action, so repeat shortcuts would animate one window twice, concurrently.
    ///
    /// Main-thread only, so no lock.
    private var timers: [AccessibilityElement: Timer] = [:]

    func animate(_ windowElement: AccessibilityElement,
                 to targetRect: CGRect,
                 duration: TimeInterval,
                 completion: @escaping () -> Void) {
        DispatchQueue.main.async {
            self.start(windowElement, to: targetRect, duration: duration, completion: completion)
        }
    }

    private func start(_ windowElement: AccessibilityElement,
                       to targetRect: CGRect,
                       duration: TimeInterval,
                       completion: @escaping () -> Void) {

        /// Take over any animation on this window rather than racing it. Dropping the old
        /// completion is intended: that action was superseded before it landed.
        timers.removeValue(forKey: windowElement)?.invalidate()

        let startRect = windowElement.frame

        guard duration > 0,
              !startRect.isNull,
              startRect != targetRect,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        else {
            completion()
            return
        }

        let phases = Self.phases(from: startRect, to: targetRect)
        let startTime = CACurrentMediaTime()
        var landed = 0

        let timer = Timer(timeInterval: Self.frameInterval(from: startRect, to: targetRect),
                          repeats: true) { [weak self] timer in
            /// Wall clock, not a tick count: AX writes routinely overrun a frame budget, and
            /// counting ticks would stretch the animation and queue catch-up frames.
            let progress = min(1.0, (CACurrentMediaTime() - startTime) / duration)

            guard progress < 1.0 else {
                timer.invalidate()
                self?.timers.removeValue(forKey: windowElement)
                completion()
                return
            }

            let span = 1.0 / Double(phases.count)
            let index = min(phases.count - 1, Int(progress / span))

            /// A phase hands over a hair short of its target, so land it exactly before moving on.
            while landed <= index - 1 {
                phases[landed].write(windowElement, Self.blend(from: startRect, to: targetRect, eased: 1))
                landed += 1
            }

            let local = progress / span - Double(index)
            let eased = phases.count == 1 ? Self.easeOutQuad(local)
                      : index == 0 ? Self.easeInQuad(local)
                      : Self.easeOutQuad(local)

            phases[index].write(windowElement, Self.blend(from: startRect, to: targetRect, eased: eased))
        }

        /// `.common` keeps frames coming while a menu or drag is tracking the run loop.
        RunLoop.main.add(timer, forMode: .common)

        timers[windowElement] = timer
    }

    /// Ticks at the refresh rate of the display the window is on. A cross-display move takes the
    /// faster of the two ends, since the window is visible on both while it travels.
    private static func frameInterval(from startRect: CGRect, to targetRect: CGRect) -> TimeInterval {
        var framesPerSecond = fallbackFramesPerSecond

        if #available(macOS 12.0, *) {
            let screens = NSScreen.screens
            let rates = [startRect, targetRect].compactMap {
                screenDetection.screenContaining($0, screens: screens)?.maximumFramesPerSecond
            }
            if let fastest = rates.max(), fastest > 0 {
                framesPerSecond = Double(fastest)
            }
        }

        return 1.0 / framesPerSecond
    }

    /// One animated attribute. A frame writes exactly one.
    ///
    /// There is no atomic frame write in the Accessibility API, and a size write pins the window's
    /// top-left. A frame writing both would pass through an intermediate rect, leaving whichever
    /// edge is not the top-left briefly wrong — the wobble.
    enum Phase {
        case position, size

        func write(_ windowElement: AccessibilityElement, _ rect: CGRect) {
            switch self {
            case .position: windowElement.setAnimationPosition(rect.origin)
            case .size: windowElement.setAnimationSize(rect.size)
            }
        }
    }

    /// Growing, move before resizing, so the window travels at its old smaller size and always
    /// fits where it is going. Shrinking, the reverse: arriving at the new origin while still at
    /// the old size leaves it overhanging the screen, where AppKit may clamp it.
    static func phases(from startRect: CGRect, to targetRect: CGRect) -> [Phase] {
        var phases: [Phase] = []
        if startRect.origin != targetRect.origin { phases.append(.position) }
        if startRect.size != targetRect.size { phases.append(.size) }

        let grows = targetRect.width > startRect.width || targetRect.height > startRect.height
        if phases.count == 2, !grows { phases.reverse() }

        return phases
    }

    /// Raise the exponent for a snappier start, at the cost of a bigger first-frame step: at 0.3 s
    /// and 120 Hz a quintic covers 13% of the distance by the first frame, a quadratic 5.5%.
    static func easeOutQuad(_ t: Double) -> Double {
        let p = 1.0 - t
        return 1.0 - p * p
    }

    /// For the first of two phases, so it ends at the speed the second begins at — velocity is
    /// continuous across the handover and the pair reads as one movement.
    static func easeInQuad(_ t: Double) -> Double {
        t * t
    }

    static func blend(from startRect: CGRect, to endRect: CGRect, eased: Double) -> CGRect {
        let f = CGFloat(eased)
        return CGRect(x: startRect.origin.x + (endRect.origin.x - startRect.origin.x) * f,
                      y: startRect.origin.y + (endRect.origin.y - startRect.origin.y) * f,
                      width: startRect.size.width + (endRect.size.width - startRect.size.width) * f,
                      height: startRect.size.height + (endRect.size.height - startRect.size.height) * f)
    }

    static func interpolate(from startRect: CGRect, to endRect: CGRect, progress: Double) -> CGRect {
        blend(from: startRect, to: endRect, eased: easeOutQuad(progress))
    }
}
