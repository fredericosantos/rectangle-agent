//
//  AnimatedWindowMover.swift
//  Rectangle
//
//  Created for window animation feature
//

import Cocoa

/// Paints the intermediate frames of a window move before the authoritative move happens.
///
/// Deliberately *not* a `WindowMover`. The mover chain is synchronous, and `WindowManager`
/// reads the live window frame immediately after running it — to record undo history, to warp
/// the cursor, and to detect a cross-display resize that macOS clamped. An asynchronous mover
/// sitting in that chain reports the *pre-move* frame to all three, and `BestEffortWindowMover`
/// running behind it clamps against a window that hasn't moved yet.
///
/// So this only animates. `WindowManager` runs the standard chain in `completion`, once the
/// window has arrived, and everything downstream sees a real frame.
///
/// Every frame is a real resize: one synchronous Accessibility write, an IPC into the owning app,
/// which re-lays-out its content at every intermediate size. The animation is therefore only ever
/// as smooth as the target app is responsive, and the write count per frame is the main thing
/// under our control. Keep it at one — see the note on `animatesSize` in `start`.
class AnimatedWindowMover {

    static let shared = AnimatedWindowMover()

    private static let fallbackFramesPerSecond = 60.0

    private static let screenDetection = ScreenDetection()

    /// Keyed by `AccessibilityElement`, which hashes on the wrapped `AXUIElement`. Keying on
    /// `ObjectIdentifier` does not work: `getFrontWindowElement()` builds a fresh wrapper for
    /// every action, so the identity never matches across two actions and rapid repeat
    /// shortcuts animate the same window twice, concurrently.
    ///
    /// Main-thread only — `animate` hops to main, which is also where `Timer` needs to run, so
    /// no lock is involved.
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

        /// Take over any animation already running on this window instead of racing it. The old
        /// completion is dropped on purpose — that action was superseded before it landed, so it
        /// should not record history or warp the cursor.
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

        /// Never animate both attributes at once.
        ///
        /// A size write pins the window's top-left and extends the opposite edges, so a frame that
        /// writes both a position and a size passes through an intermediate rect — the API has no
        /// atomic frame write — and whichever edge is not the top-left is briefly wrong by that
        /// frame's travel. Moving the origin to its destination up front and then animating only
        /// the size leaves exactly one attribute changing per frame, so there is no intermediate
        /// rect to be wrong, and each frame costs one IPC instead of two.
        ///
        /// The window jumps to its destination corner and grows into place rather than travelling
        /// there. On a shrink it briefly overhangs the screen, since it is at the new origin while
        /// still at the old size; the authoritative `setFrame` clears that up.
        let animatesSize = startRect.size != targetRect.size
        if animatesSize {
            windowElement.setAnimationPosition(targetRect.origin)
        }

        let startTime = CACurrentMediaTime()

        let timer = Timer(timeInterval: Self.frameInterval(from: startRect, to: targetRect),
                          repeats: true) { [weak self] timer in
            /// Progress comes off the wall clock rather than a tick count. AX writes are
            /// synchronous cross-process IPC and routinely overrun a 16 ms budget; counting ticks
            /// would stretch the animation past its duration and queue a burst of catch-up frames.
            let progress = min(1.0, (CACurrentMediaTime() - startTime) / duration)

            guard progress < 1.0 else {
                timer.invalidate()
                self?.timers.removeValue(forKey: windowElement)
                /// The caller's authoritative `setFrame` lands the window exactly, and does the
                /// size/position/size dance and the enhanced-UI bracketing that a real move needs.
                completion()
                return
            }

            let rect = Self.interpolate(from: startRect, to: targetRect, progress: progress)
            if animatesSize {
                windowElement.setAnimationSize(rect.size)
            } else {
                windowElement.setAnimationPosition(rect.origin)
            }
        }

        /// `.common` keeps frames coming while a menu or a window drag is tracking the run loop.
        RunLoop.main.add(timer, forMode: .common)

        timers[windowElement] = timer
    }

    /// Ticks at the refresh rate of the display the window is actually on, so a 120 Hz or 240 Hz
    /// screen animates at its own rate instead of in 60 Hz steps. A move that crosses displays
    /// takes the faster of the two ends, since the window is visible on both while it travels.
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

    /// Ease-out quadratic: decelerating, with a gentle enough opening that the first frame doesn't
    /// lurch. The exponent is not only a matter of feel — the Accessibility API has no atomic
    /// frame write, so a frame that moves *and* resizes is briefly wrong on whichever edge is not
    /// the window's top-left, by that frame's travel. An ease-out front-loads travel, so the first
    /// frame is the worst one: at 0.3 s and 120 Hz a quintic has already covered 13% of the
    /// distance, a quadratic 5.5%.
    ///
    /// Raise it for a snappier start and pay in first-frame wobble, in that order.
    static func easeOutQuad(_ t: Double) -> Double {
        let p = 1.0 - t
        return 1.0 - p * p
    }

    /// Origin and size both ease out monotonically — nothing travels past its target.
    static func interpolate(from startRect: CGRect, to endRect: CGRect, progress: Double) -> CGRect {
        let eased = CGFloat(easeOutQuad(progress))
        return CGRect(x: startRect.origin.x + (endRect.origin.x - startRect.origin.x) * eased,
                      y: startRect.origin.y + (endRect.origin.y - startRect.origin.y) * eased,
                      width: startRect.size.width + (endRect.size.width - startRect.size.width) * eased,
                      height: startRect.size.height + (endRect.size.height - startRect.size.height) * eased)
    }
}
