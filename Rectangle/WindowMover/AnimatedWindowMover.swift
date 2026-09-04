//
//  AnimatedWindowMover.swift
//  Rectangle
//
//  Created for window animation feature
//

import Cocoa

/// The curve an animated window move follows, as a user preference.
///
/// All of these are ease-*outs*: fast off the mark, settling at the end. That is the right shape
/// for a window that is being thrown somewhere, and an ease-in would make every action feel
/// sluggish to start. `linear` is included mostly as a reference point.
///
/// The exponent is not only a matter of feel. There is no atomic frame write in the Accessibility
/// API, so a frame that moves *and* resizes is briefly wrong on whichever edge is not the window's
/// top-left, by that frame's travel — and an ease-out front-loads travel, making the opening frame
/// the worst one. Steeper curves start snappier and wobble more. The `firstFrameTravel` figures
/// below are that cost, measured for the first frame of a 0.2 s move at 60 fps.
enum WindowAnimationEasing: Int, CaseIterable {
    case linear = 0
    case quadratic = 1
    case cubic = 2
    case quintic = 3
    case sine = 4
    case exponential = 5
    case back = 6

    /// `t` runs 0...1 and the result must be pinned to exactly 0 and 1 at the ends, or the window
    /// starts or finishes somewhere it shouldn't and the authoritative move corrects it visibly.
    func apply(_ t: Double) -> Double {
        let p = 1.0 - t

        switch self {
        case .linear:
            return t
        case .quadratic:
            return 1.0 - p * p
        case .cubic:
            return 1.0 - p * p * p
        case .quintic:
            return 1.0 - p * p * p * p * p
        case .sine:
            return sin(t * .pi / 2)
        case .exponential:
            return t >= 1.0 ? 1.0 : 1.0 - pow(2, -10 * t)
        case .back:
            /// Overshoots the target and settles back onto it. `c1` is the back-easing
            /// coefficient, not the overshoot itself: peak overshoot is
            /// `1 + (c1+1)q³ + c1q²` at `q = -2c1 / 3(c1+1)`, which for 1.17 is ~5% of the
            /// travel. The classic value is 1.70158, or ~10%.
            ///
            /// Overshoot carries the *origin* past its target, so a window landing against a
            /// screen edge travels beyond it before settling. Anything that clamps it there shows
            /// up as a glitch on arrival.
            let c1 = 1.17
            let q = t - 1.0
            return 1.0 + (c1 + 1.0) * q * q * q + c1 * q * q
        }
    }

    /// How far the first frame of a 0.2 s move at 60 fps travels, as a fraction of the whole. The
    /// wobble described above is proportional to this.
    var firstFrameTravel: Double {
        apply(1.0 / 60.0 / 0.2)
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
/// under our control.
class AnimatedWindowMover {

    static let shared = AnimatedWindowMover()

    /// Bounds for the user-editable frame rate. The floor keeps an animation from becoming a
    /// slideshow; the ceiling is well past any current display and stops a stray value from
    /// flooding the target app with writes.
    static let minimumFramesPerSecond = 15.0
    static let maximumFramesPerSecond = 240.0

    /// Keyed by `AccessibilityElement`, which hashes on the wrapped `AXUIElement`. Keying on
    /// `ObjectIdentifier` does not work: `getFrontWindowElement()` builds a fresh wrapper for
    /// every action, so the identity never matches across two actions and rapid repeat
    /// shortcuts animate the same window twice, concurrently.
    ///
    /// Main-thread only — `animate` hops to main, which is also where `Timer` needs to run, so
    /// no lock is involved.
    ///
    /// `restoresEnhancedUI` is the obligation to turn the app's `AXEnhancedUserInterface` back on,
    /// held for the length of the animation rather than per frame — see
    /// `disableEnhancedUserInterfaceForAnimation()`.
    private var animations: [AccessibilityElement: (timer: Timer, target: CGRect, restoresEnhancedUI: Bool)] = [:]

    /// Where an in-flight animation is heading, if there is one.
    ///
    /// A shortcut pressed mid-animation must reason about where the window is going, not the
    /// transient frame it happens to occupy at that instant. Reading the live frame instead makes
    /// `WindowManager` believe the window was moved by something other than Rectangle, which drops
    /// the action history that drives cycling, overwrites the restore rect with a halfway frame,
    /// and hands the calculation a rect the user never saw the window at.
    func targetFrame(for windowElement: AccessibilityElement) -> CGRect? {
        animations[windowElement]?.target
    }

    /// Drops any animation in flight on this window without running its completion.
    ///
    /// For the paths that write a window's frame themselves instead of going through `animate` —
    /// `.restore` is one, and it returns from `WindowManager.execute` before any of the animated
    /// machinery. A live animation would otherwise keep writing frames over the restored window
    /// and its authoritative move would land it back at the destination the user just undid.
    ///
    /// Unlike a takeover inside `start`, the enhanced-UI bracket is closed rather than inherited:
    /// nothing is going to reopen it.
    func cancel(_ windowElement: AccessibilityElement) {
        guard let animation = animations.removeValue(forKey: windowElement) else { return }
        animation.timer.invalidate()
        if animation.restoresEnhancedUI { windowElement.restoreEnhancedUserInterfaceAfterAnimation() }
    }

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
        ///
        /// Its enhanced-UI bracket is inherited rather than closed and reopened: the app's
        /// setting still has to come back exactly once, and re-disabling what is already disabled
        /// would cost two more round trips and read back `false`, losing the obligation.
        let superseded = animations.removeValue(forKey: windowElement)
        superseded?.timer.invalidate()
        let inheritedEnhancedUI = superseded?.restoresEnhancedUI ?? false

        let startRect = windowElement.frame

        guard duration > 0,
              !startRect.isNull,
              startRect != targetRect,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        else {
            if inheritedEnhancedUI { windowElement.restoreEnhancedUserInterfaceAfterAnimation() }
            completion()
            return
        }

        /// Once for the whole animation, not once per frame: without this every intermediate
        /// frame is written in the mode `setFrame` disables precisely because some apps fight
        /// size writes while it is on.
        let restoresEnhancedUI = windowElement.disableEnhancedUserInterfaceForAnimation() || inheritedEnhancedUI

        /// A pure move needs no size write at all.
        let animatesSize = startRect.size != targetRect.size
        let startTime = CACurrentMediaTime()

        /// Frames actually delivered, and the time spent inside AX writes. The two together give
        /// the ceiling: a frame cannot arrive faster than its writes complete, so the mean write
        /// cost is the real cap on frame rate, not the timer interval. Logged on completion.
        var frames = 0
        var writeTime: TimeInterval = 0

        let timer = Timer(timeInterval: Self.frameInterval, repeats: true) { [weak self] timer in
            /// Progress comes off the wall clock rather than a tick count. AX writes are
            /// synchronous cross-process IPC and routinely overrun a 16 ms budget; counting ticks
            /// would stretch the animation past its duration and queue a burst of catch-up frames.
            let progress = min(1.0, (CACurrentMediaTime() - startTime) / duration)

            /// Stopping is always safe, at any progress: the caller's authoritative `setFrame`
            /// lands the window exactly, and does the size/position/size dance a real move needs.
            func finish() {
                timer.invalidate()
                self?.animations.removeValue(forKey: windowElement)
                Self.logFrameRate(frames: frames,
                                  writeTime: writeTime,
                                  elapsed: CACurrentMediaTime() - startTime)
                if restoresEnhancedUI { windowElement.restoreEnhancedUserInterfaceAfterAnimation() }
                completion()
            }

            guard progress < 1.0 else {
                finish()
                return
            }

            let rect = Self.interpolate(from: startRect, to: targetRect, progress: progress)
            let writeStart = CACurrentMediaTime()

            /// Resize before moving. A size write pins the window's top-left, so resizing first
            /// grows or shrinks against the origin the window already has, and the move then
            /// carries the finished size to where it belongs.
            if animatesSize {
                windowElement.setAnimationSize(rect.size)
            }
            windowElement.setAnimationPosition(rect.origin)

            writeTime += CACurrentMediaTime() - writeStart
            frames += 1

            /// The app cannot keep up, so stop asking it to. Every further frame would queue
            /// behind writes that already overran their slot, which makes the window arrive late
            /// rather than smoothly.
            if Self.exceedsFrameBudget(frames: frames, writeTime: writeTime, frameInterval: Self.frameInterval) {
                Logger.log("animation: AX writes exceed the frame budget, skipping to the final frame")
                finish()
            }
        }

        /// `.common` keeps frames coming while a menu or a window drag is tracking the run loop.
        RunLoop.main.add(timer, forMode: .common)

        animations[windowElement] = (timer, targetRect, restoresEnhancedUI)
    }

    /// Whether the measurement `logFrameRate` reports has already ruled out the configured rate.
    ///
    /// A frame cannot arrive faster than its own writes complete, so a mean write cost above the
    /// frame interval means the animation is running at less than the requested rate no matter
    /// what the timer does — and the shortfall compounds, because the timer keeps firing.
    static func exceedsFrameBudget(frames: Int, writeTime: TimeInterval, frameInterval: TimeInterval) -> Bool {
        frames > 0 && writeTime / Double(frames) > frameInterval
    }

    /// What the animation actually managed, versus what it could have.
    ///
    /// `delivered` is the frame rate the window really moved at. `ceiling` is what the AX writes
    /// alone would allow if nothing else cost anything — the hard cap, since a frame cannot arrive
    /// faster than its own writes complete. When the two are close, the target app's IPC is the
    /// limit and a shorter timer interval buys nothing; when delivered is far below the ceiling,
    /// the limit is elsewhere (timer scheduling, or the display simply not refreshing that fast).
    private static func logFrameRate(frames: Int, writeTime: TimeInterval, elapsed: TimeInterval) {
        guard frames > 0, writeTime > 0, elapsed > 0 else { return }

        Logger.log(String(format: "animation: %d frames in %.0f ms — %.0f fps delivered, "
                                  + "%.2f ms mean in AX writes (%.0f fps ceiling)",
                          frames, elapsed * 1000, Double(frames) / elapsed,
                          writeTime / Double(frames) * 1000, Double(frames) / writeTime))
    }

    /// How often to write a frame, from the preference. Clamped because the value is user-editable
    /// and a zero or negative interval would spin the run loop.
    ///
    /// Asking for more frames than the display composites cannot make the window move more often;
    /// past that point the extra writes only add AX traffic. `logFrameRate` reports what a given
    /// setting actually achieved against a given app.
    private static var frameInterval: TimeInterval {
        let framesPerSecond = Double(Defaults.windowAnimationFramesPerSecond.value)
        return 1.0 / min(max(framesPerSecond, minimumFramesPerSecond), maximumFramesPerSecond)
    }

    /// The origin follows the configured curve — see `WindowAnimationEasing`. The size follows it
    /// too, except that it never travels past its target: overshoot is for position only.
    ///
    /// A size overshoot is not a squash, it is a real resize, so the app re-lays-out its content
    /// at a size it was never asked for. Worse, near a window's maximum the WindowServer silently
    /// clamps it, so the overshoot the last frames are supposed to settle back *from* never
    /// happened and those frames snap instead. Clamping the size's progress at 1 keeps it
    /// monotonic under `.back`: the size arrives slightly early and holds while the origin
    /// finishes its swing.
    static func interpolate(from startRect: CGRect,
                            to endRect: CGRect,
                            progress: Double,
                            easing: WindowAnimationEasing = Defaults.windowAnimationEasing.value) -> CGRect {
        let eased = CGFloat(easing.apply(progress))
        let sizeEased = min(eased, 1.0)
        return CGRect(x: startRect.origin.x + (endRect.origin.x - startRect.origin.x) * eased,
                      y: startRect.origin.y + (endRect.origin.y - startRect.origin.y) * eased,
                      width: startRect.size.width + (endRect.size.width - startRect.size.width) * sizeEased,
                      height: startRect.size.height + (endRect.size.height - startRect.size.height) * sizeEased)
    }
}
