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
/// Every frame costs one to three synchronous Accessibility writes — each an IPC into the owning
/// app, which re-lays-out its content at every intermediate size — so the animation is only ever
/// as smooth as that app is responsive. There is also no atomic frame write in the API, so a
/// frame that both moves and resizes always passes through an intermediate rect, and whichever
/// edge is not the window's top-left is briefly wrong.
///
/// Apple's own window animations have neither problem because they do not animate window frames
/// at all: the WindowServer transforms the window's existing backing surface and sets the real
/// frame once, so the app lays out once and every intermediate frame is a GPU transform. That is
/// `SLSSetWindowTransform`, and it is not available here — the WindowServer accepts a transform
/// for a window owned by another connection, returns success, and does not composite it. Dock.app
/// holds the only privileged connection, so reaching it means disabling SIP and injecting into
/// Dock, which is what yabai does and why its own docs list "enable window animations" under the
/// features that require SIP. Verified on macOS 27, 2026-08-07.
///
/// So the Accessibility API is the ceiling for a normally-installed app, and its per-frame cost
/// and its lack of atomicity are structural. Don't re-litigate without new evidence.
class AnimatedWindowMover {

    static let shared = AnimatedWindowMover()

    private static let fallbackFramesPerSecond = 60.0

    /// A runaway `windowAnimationDuration` would leave windows crawling for minutes with no way
    /// to tell the app is working, so the preference is honoured only up to this.
    private static let maxDuration: TimeInterval = 2.0

    private static let screenDetection = ScreenDetection()

    private class Animation {
        let timer: Timer
        /// True when we disabled AXEnhancedUserInterface and still owe a restore.
        let enhancedUIToRestore: Bool

        init(timer: Timer, enhancedUIToRestore: Bool) {
            self.timer = timer
            self.enhancedUIToRestore = enhancedUIToRestore
        }
    }

    /// Keyed by `AccessibilityElement`, which hashes on the wrapped `AXUIElement`. Keying on
    /// `ObjectIdentifier` does not work: `getFrontWindowElement()` builds a fresh wrapper for
    /// every action, so the identity never matches across two actions and rapid repeat
    /// shortcuts animate the same window twice, concurrently.
    ///
    /// Main-thread only — `animate` hops to main, which is also where `Timer` needs to run, so
    /// no lock is involved.
    private var animations: [AccessibilityElement: Animation] = [:]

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
        let inherited = cancel(windowElement)

        let startRect = windowElement.frame
        let duration = min(duration, Self.maxDuration)

        guard duration > 0,
              !startRect.isNull,
              startRect != targetRect,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        else {
            completion()
            restoreEnhancedUI(windowElement, inherited)
            return
        }

        let enhancedUIToRestore = inherited ?? disableEnhancedUI(windowElement)

        /// Size writes are the expensive part of an AX frame update and a pure move never needs
        /// them, so skip them when only the origin changes.
        let animatesSize = startRect.size != targetRect.size

        /// Which way the window is heading decides the write order within a frame — see
        /// `setAnimationFrame`. The easing is monotonic, so every frame grows if the move as a
        /// whole grows; this is settled once rather than per frame.
        let grows = targetRect.width > startRect.width || targetRect.height > startRect.height
        let startTime = CACurrentMediaTime()
        let frameInterval = Self.frameInterval(from: startRect, to: targetRect)

        let timer = Timer(timeInterval: frameInterval, repeats: true) { [weak self] timer in
            /// Progress comes off the wall clock rather than a tick count. AX writes are
            /// synchronous cross-process IPC and routinely overrun a 16 ms budget; counting ticks
            /// would stretch the animation past its duration and queue a burst of catch-up frames.
            let progress = min(1.0, (CACurrentMediaTime() - startTime) / duration)

            guard progress < 1.0 else {
                timer.invalidate()
                self?.animations.removeValue(forKey: windowElement)
                /// The last interpolated frame is left slightly short of the target on purpose:
                /// the caller's authoritative move lands it exactly, and does the
                /// size/position/size dance that a cross-display move needs. Enhanced UI stays
                /// off across that move and is restored after it.
                completion()
                self?.restoreEnhancedUI(windowElement, enhancedUIToRestore)
                return
            }

            let rect = Self.interpolate(from: startRect, to: targetRect, progress: progress)
            windowElement.setAnimationFrame(rect, adjustSize: animatesSize, growing: grows)
        }

        /// `.common` keeps frames coming while a menu or a window drag is tracking the run loop.
        RunLoop.main.add(timer, forMode: .common)

        animations[windowElement] = Animation(timer: timer, enhancedUIToRestore: enhancedUIToRestore)
    }

    /// Ticks at the refresh rate of the display the window is actually on, so a 120 Hz or 240 Hz
    /// screen animates at its own rate instead of in 60 Hz steps.
    ///
    /// A move that crosses displays takes the faster of the two ends — the window is visible on
    /// both during the animation, and dropping to the slower rate would visibly coarsen it.
    ///
    /// ponytail: a `Timer` is not vsync-aligned, so this sets the *rate* but not the phase.
    /// `NSScreen.displayLink(target:selector:)` (macOS 14+) would lock to the actual refresh and
    /// follow ProMotion's variable rate. Not worth it while each frame's AX write — a synchronous
    /// round trip to another process — is the real limiter: at 240 Hz the 4 ms budget is already
    /// shorter than a slow app's response, and the wall-clock progress absorbs the overrun.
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

    /// - Returns: the cancelled animation's pending enhanced-UI restore, or nil if there was no
    ///   animation in flight for this window.
    @discardableResult
    private func cancel(_ windowElement: AccessibilityElement) -> Bool? {
        guard let animation = animations.removeValue(forKey: windowElement) else { return nil }
        animation.timer.invalidate()
        return animation.enhancedUIToRestore
    }

    /// Mirrors `AccessibilityElement.setFrame`, except it brackets the whole animation rather
    /// than each frame — otherwise an app with enhanced UI on gets toggled once per frame.
    private func disableEnhancedUI(_ windowElement: AccessibilityElement) -> Bool {
        guard windowElement.enhancedUserInterface == true else { return false }
        Logger.log("AXEnhancedUserInterface was enabled, will disable for the duration of the animation")
        windowElement.enhancedUserInterface = false
        return true
    }

    private func restoreEnhancedUI(_ windowElement: AccessibilityElement, _ wasEnabled: Bool?) {
        guard wasEnabled == true, Defaults.enhancedUI.value == .disableEnable else { return }
        windowElement.enhancedUserInterface = true
    }

    /// Ease-out quadratic: decelerating, but with a far gentler opening than a higher-order curve.
    ///
    /// The exponent is a wobble control, not just a matter of feel. There is no atomic frame write
    /// in the Accessibility API, so within a frame that moves *and* resizes, whichever edge is not
    /// the window's top-left is transiently off by that frame's travel — and an ease-out
    /// front-loads travel into the very first frames. At 0.3 s and 120 Hz the first frame sits at
    /// `t = 0.028`, where a quintic has already covered 13% of the distance; quadratic covers 5.5%.
    /// That is the difference between a ~100 px lurch on the opening frame of a full-height move
    /// and a ~40 px one.
    ///
    /// Raising the exponent buys a snappier start and pays for it in first-frame wobble, in that
    /// order. Don't raise it without re-checking a maximize-height from the bottom of the screen,
    /// which is where the artifact shows first.
    static func easeOutQuad(_ t: Double) -> Double {
        let p = 1.0 - t
        return 1.0 - p * p
    }

    /// Bounce, disabled while we establish whether overshooting the origin is what makes a window
    /// appear to jump at a screen edge. Overshoot carries the origin *past* the target, so a
    /// window landing against an edge travels beyond it before settling, and anything that clamps
    /// it there shows up as a glitch.
    ///
    /// To restore: put `easeOutBack` back on the origin in `interpolate`.
    ///
    /// Back-easing coefficient, not the overshoot itself. Peak overshoot is
    /// `f(p) = 1 + (c1+1)p³ + c1p²` evaluated at `p = -2c1 / 3(c1+1)`; 1.17 puts it at ~5.0% of
    /// the travel distance. There is no clean closed form for the inverse, so it was solved by
    /// hand. The classic value is 1.70158 (~10%).
//    private static let overshoot = 1.17
//
//    /// Ease-out-back: overshoots the target, then settles back onto it. Pinned to exactly 0 and 1
//    /// at the ends, so the window still starts and finishes where it should.
//    ///
//    /// Applied to the window's origin only — never its size. A size overshoot is not a squash, it
//    /// is a real resize, so the app re-lays-out its content at every intermediate size.
//    static func easeOutBack(_ t: Double) -> Double {
//        let c1 = overshoot
//        let c3 = c1 + 1.0
//        let p = t - 1.0
//        return 1.0 + c3 * p * p * p + c1 * p * p
//    }

    /// Origin and size both ease out monotonically — nothing travels past its target.
    static func interpolate(from startRect: CGRect, to endRect: CGRect, progress: Double) -> CGRect {
        let origin = CGFloat(easeOutQuad(progress))
        let size = CGFloat(easeOutQuad(progress))
        return CGRect(x: startRect.origin.x + (endRect.origin.x - startRect.origin.x) * origin,
                      y: startRect.origin.y + (endRect.origin.y - startRect.origin.y) * origin,
                      width: startRect.size.width + (endRect.size.width - startRect.size.width) * size,
                      height: startRect.size.height + (endRect.size.height - startRect.size.height) * size)
    }
}
