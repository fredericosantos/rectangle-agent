//
//  RectangleTests.swift
//  RectangleTests
//
//  Created by Ryan Hanson on 6/11/19.
//  Copyright © 2019 Ryan Hanson. All rights reserved.
//

import Cocoa
import XCTest
@testable import Rectangle

class RectangleTests: XCTestCase {

    override func setUp() {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDown() {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testExample() {
        // This is an example of a functional test case.
        // Use XCTAssert and related functions to verify your tests produce the correct results.
    }

    func testPerformanceExample() {
        // This is an example of a performance test case.
        self.measure {
            // Put the code you want to measure the time of here.
        }
    }

}

class AnimatedWindowMoverTests: XCTestCase {

    /// Every curve has to be pinned at both ends: a start that isn't the start pops, and an end
    /// that isn't the end leaves the window off-target for the authoritative move to correct
    /// visibly.
    func testEveryEasingIsPinnedAtBothEnds() {
        for easing in WindowAnimationEasing.allCases {
            XCTAssertEqual(easing.apply(0), 0, accuracy: 1e-9, easing.name)
            XCTAssertEqual(easing.apply(1), 1, accuracy: 1e-9, easing.name)
        }
    }

    /// All the curves on offer are ease-*outs* except linear, so most of the distance is covered
    /// early. `back` overshoots, so it is only required not to lag.
    func testEveryEasingFrontLoadsItsTravel() {
        for easing in WindowAnimationEasing.allCases where easing != .linear {
            XCTAssertGreaterThan(easing.apply(0.5), 0.5, easing.name)
        }
        XCTAssertEqual(WindowAnimationEasing.linear.apply(0.5), 0.5, accuracy: 1e-9)
    }

    /// Only `back` may travel past its target. Anything else overshooting would drive a window
    /// past a screen edge mid-flight, which is the shape of the arrival glitch.
    func testOnlyBackOvershoots() {
        for easing in WindowAnimationEasing.allCases where easing != .back {
            for step in 0...100 {
                XCTAssertLessThanOrEqual(easing.apply(Double(step) / 100.0), 1.0, easing.name)
            }
        }
        let peak = (0...100).map { WindowAnimationEasing.back.apply(Double($0) / 100.0) }.max() ?? 0
        XCTAssertGreaterThan(peak, 1.0, "back is meant to overshoot")
        XCTAssertLessThan(peak, 1.1, "back overshoots ~5%; more than 10% is a coefficient error")
    }

    /// The dropdown is built from `allCases` and selects by raw value, so the raw values have to
    /// be stable and distinct — a collision would silently select the wrong curve.
    func testEasingRawValuesAreDistinct() {
        let rawValues = WindowAnimationEasing.allCases.map(\.rawValue)
        XCTAssertEqual(Set(rawValues).count, rawValues.count)
    }

    func testInterpolateHitsBothEndpoints() {
        let start = CGRect(x: 0, y: 0, width: 100, height: 100)
        let end = CGRect(x: 500, y: 300, width: 400, height: 200)

        for easing in WindowAnimationEasing.allCases {
            XCTAssertEqual(AnimatedWindowMover.interpolate(from: start, to: end, progress: 0, easing: easing), start)
            XCTAssertEqual(AnimatedWindowMover.interpolate(from: start, to: end, progress: 1, easing: easing), end)
        }
    }

    /// Under a monotonic curve every component is strictly between its endpoints mid-flight.
    func testInterpolateMovesAllFourComponents() {
        let start = CGRect(x: 0, y: 0, width: 100, height: 100)
        let end = CGRect(x: 500, y: 300, width: 400, height: 200)
        let mid = AnimatedWindowMover.interpolate(from: start, to: end, progress: 0.5, easing: .quadratic)

        XCTAssertGreaterThan(mid.origin.x, 0)
        XCTAssertGreaterThan(mid.origin.y, 0)

        XCTAssertGreaterThan(mid.size.width, 100)
        XCTAssertLessThan(mid.size.width, 400)
        XCTAssertGreaterThan(mid.size.height, 100)
        XCTAssertLessThan(mid.size.height, 200)
    }

    /// Negative deltas are the shrink/move-left case; a sign error here only shows up on
    /// half the actions.
    func testInterpolateHandlesNegativeDeltas() {
        let start = CGRect(x: 500, y: 300, width: 400, height: 200)
        let end = CGRect(x: 0, y: 0, width: 100, height: 100)
        let mid = AnimatedWindowMover.interpolate(from: start, to: end, progress: 0.5, easing: .quadratic)

        XCTAssertLessThan(mid.origin.x, 500)
        XCTAssertLessThan(mid.origin.y, 300)

        XCTAssertLessThan(mid.size.width, 400)
        XCTAssertGreaterThan(mid.size.width, 100)
    }

    /// Under a monotonic curve nothing travels past its target on any component — an origin that
    /// overshoots a screen edge is the suspect for windows appearing to jump on arrival.
    func testNothingOvershootsUnderAMonotonicCurve() {
        let start = CGRect(x: 0, y: 0, width: 100, height: 100)
        let end = CGRect(x: 800, y: 600, width: 400, height: 400)

        for step in 0...100 {
            let rect = AnimatedWindowMover.interpolate(from: start, to: end, progress: Double(step) / 100.0, easing: .quadratic)
            XCTAssertLessThanOrEqual(rect.origin.x, end.origin.x)
            XCTAssertLessThanOrEqual(rect.origin.y, end.origin.y)
            XCTAssertLessThanOrEqual(rect.size.width, end.size.width)
            XCTAssertLessThanOrEqual(rect.size.height, end.size.height)
        }
    }

    /// The gap Rectangle inserts between a window and the screen edge. `alignedOrigin` treats an
    /// area within this distance of the visible frame as being against that edge.
    private var gap: CGFloat { CGFloat(Defaults.gapSize.value) }

    /// A screen-sized visible frame in bottom-left coordinates, matching what the movers receive.
    private var visibleFrame: CGRect { CGRect(x: 0, y: 0, width: 1600, height: 1000) }

    /// `screenFlipped` measures against the real main display, so a test that asserts on y — not
    /// just on x, where both coordinate systems agree — has to use that display's frame as its
    /// visible frame, or the flip and the fixture disagree about where the bottom is.
    private var mainScreenFrame: CGRect { NSScreen.screens[0].frame }

    /// A fixed-size window sent to the right half must sit against the right edge of that half,
    /// not float in the middle of it. This is the case that reads as broken: the window looks
    /// like it ignored the command.
    func testFixedSizeWindowHugsTheRightEdge() {
        let window = CGRect(x: 0, y: 0, width: 400, height: 300)
        let rightHalf = CGRect(x: 800 + gap, y: gap, width: 800 - gap * 2, height: 1000 - gap * 2)

        let placed = CenteringFixedSizedWindowMover.aligned(window, in: rightHalf, visibleFrameOfScreen: visibleFrame)

        XCTAssertEqual(placed.size, window.size, "a fixed-size window must keep its size")
        XCTAssertEqual(placed.maxX, rightHalf.maxX, accuracy: 0.5)
        XCTAssertEqual(visibleFrame.maxX - placed.maxX, gap, accuracy: 0.5, "gap must survive")
    }

    func testFixedSizeWindowHugsTheLeftEdge() {
        let window = CGRect(x: 1200, y: 0, width: 400, height: 300)
        let leftHalf = CGRect(x: gap, y: gap, width: 800 - gap * 2, height: 1000 - gap * 2)

        let placed = CenteringFixedSizedWindowMover.aligned(window, in: leftHalf, visibleFrameOfScreen: visibleFrame)

        XCTAssertEqual(placed.minX, leftHalf.minX, accuracy: 0.5)
        XCTAssertEqual(placed.minX - visibleFrame.minX, gap, accuracy: 0.5, "gap must survive")
    }

    /// An area spanning both edges is a maximize, where centering is the right answer.
    func testFixedSizeWindowCentersWhenAreaSpansBothEdges() {
        let window = CGRect(x: 0, y: 0, width: 400, height: 300)
        let full = CGRect(x: gap, y: gap, width: 1600 - gap * 2, height: 1000 - gap * 2)

        let placed = CenteringFixedSizedWindowMover.aligned(window, in: full, visibleFrameOfScreen: visibleFrame)

        XCTAssertEqual(placed.midX, full.midX, accuracy: 0.5)
    }

    /// An area touching neither edge is a centering action, so centering is right there too.
    func testFixedSizeWindowCentersWhenAreaTouchesNeitherEdge() {
        let window = CGRect(x: 0, y: 0, width: 200, height: 300)
        let middle = CGRect(x: 600, y: 300, width: 400, height: 400)

        let placed = CenteringFixedSizedWindowMover.aligned(window, in: middle, visibleFrameOfScreen: visibleFrame)

        XCTAssertEqual(placed.midX, middle.midX, accuracy: 0.5)
    }

    /// Cycling a right-side action through 1/2, 2/3 and 1/3 changes the proposed area's width but
    /// never its right edge. A window that refuses to resize must therefore land in the same
    /// place every time — the drift this is guarding against was a window chasing each proposed
    /// origin while keeping one width.
    func testRepeatedRightSideActionsDoNotMoveAnUnresizableWidth() {
        let window = CGRect(x: 0, y: 0, width: 700, height: 400)

        let placements = [0.5, 2.0 / 3.0, 1.0 / 3.0].map { fraction -> CGRect in
            let width = 1600 * fraction
            let area = CGRect(x: 1600 - width + gap, y: gap, width: width - gap * 2, height: 1000 - gap * 2)
            return CenteringFixedSizedWindowMover.aligned(window, in: area, visibleFrameOfScreen: visibleFrame)
        }

        for placement in placements.dropFirst() {
            XCTAssertEqual(placement.origin.x, placements[0].origin.x, accuracy: 0.5)
        }
    }

    /// Cycling a centre action walks through concentric areas of different widths. They share a
    /// midpoint, so a window that refuses to resize must stay put rather than shuffle around
    /// inside them.
    func testRepeatedCenterActionsDoNotMoveAnUnresizableWidth() {
        let window = CGRect(x: 0, y: 0, width: 700, height: 400)

        let placements = [0.5, 2.0 / 3.0, 1.0 / 3.0].map { fraction -> CGRect in
            let width = 1600 * fraction
            let area = CGRect(x: (1600 - width) / 2, y: 200, width: width, height: 600)
            return CenteringFixedSizedWindowMover.aligned(window, in: area, visibleFrameOfScreen: visibleFrame)
        }

        for placement in placements.dropFirst() {
            XCTAssertEqual(placement.origin.x, placements[0].origin.x, accuracy: 0.5)
        }
    }

    /// A window wider than the area it is sent to still has to respect the edge it was sent
    /// toward — centering an oversized window breaks the gap on both sides at once.
    func testOversizedFixedSizeWindowStillHugsTheRightEdge() {
        let window = CGRect(x: 0, y: 0, width: 1000, height: 300)
        let rightHalf = CGRect(x: 800 + gap, y: gap, width: 800 - gap * 2, height: 1000 - gap * 2)

        let placed = CenteringFixedSizedWindowMover.aligned(window, in: rightHalf, visibleFrameOfScreen: visibleFrame)

        XCTAssertEqual(placed.maxX, rightHalf.maxX, accuracy: 0.5)
    }

    /// maximizeHeight proposes the window's own x and width with the screen's full height, so the
    /// horizontal axis must come back untouched — including when the WindowServer reports a
    /// maximum width narrower than the window already is. Substituting that clamped width would
    /// make the proposed area wider than the window and slide it sideways on a vertical action.
    func testMaximizeHeightLeavesTheHorizontalAxisAlone() {
        let window = CGRect(x: 137, y: 400, width: 620, height: 300)
        let proposed = CGRect(x: window.minX, y: gap, width: window.width, height: 1000 - gap * 2)

        let achievableSizes = [proposed.size,                                   // fully resizable
                               window.size,                                     // cannot grow taller
                               CGSize(width: 400, height: proposed.height)]      // narrower than it is
        for achievable in achievableSizes {
            let placed = WindowManager.destination(proposedRect: proposed, currentRect: window,
                                                   isFixedSize: false, achievableSize: achievable,
                                                   visibleFrameOfScreen: visibleFrame, action: nil)
            XCTAssertEqual(placed.minX, window.minX, accuracy: 0.5, "achievable \(achievable)")
            XCTAssertEqual(placed.width, window.width, accuracy: 0.5, "achievable \(achievable)")
        }
    }

    /// A half-width action does ask about the horizontal axis, so a window that cannot take the
    /// proposed width must still be re-anchored to the edge it was sent toward.
    func testAClampedWidthStillReanchorsWhenTheActionAsksForOne() {
        let window = CGRect(x: 0, y: 0, width: 700, height: 400)
        let rightHalf = CGRect(x: 800 + gap, y: gap, width: 800 - gap * 2, height: 1000 - gap * 2)

        let placed = WindowManager.destination(proposedRect: rightHalf, currentRect: window,
                                               isFixedSize: false, achievableSize: window.size,
                                               visibleFrameOfScreen: visibleFrame, action: nil)

        XCTAssertEqual(placed.width, window.width, accuracy: 0.5)
        XCTAssertEqual(placed.maxX, rightHalf.maxX, accuracy: 0.5)
    }

    /// The WindowServer has no constraint record for a window it has only just seen — a freshly
    /// opened window reports zeroes for the first seconds of its life. A resizable window must
    /// then take the size it was asked for, exactly as upstream does with no query at all.
    /// Falling back to the window's own size writes the size it already has: the window moves
    /// without ever resizing until the app publishes its constraints.
    func testUnknownConstraintsSendAResizableWindowToTheProposedRect() {
        let screen = mainScreenFrame
        let window = CGRect(x: 137, y: 400, width: 620, height: 300)
        let proposed = CGRect(x: screen.midX + gap, y: gap,
                              width: screen.width / 2 - gap * 2, height: screen.height - gap * 2)

        let placed = WindowManager.destination(proposedRect: proposed, currentRect: window,
                                               isFixedSize: false, achievableSize: nil,
                                               visibleFrameOfScreen: screen, action: nil)

        XCTAssertEqual(placed, proposed)
    }

    /// A fixed-size window keeps its own size whatever the query says, so an unknown answer still
    /// has to place that size inside the proposed area rather than adopt the area's size.
    func testUnknownConstraintsKeepAFixedSizeWindowsOwnSize() {
        let window = CGRect(x: 137, y: 400, width: 620, height: 300)
        let rightHalf = CGRect(x: 800 + gap, y: gap, width: 800 - gap * 2, height: 1000 - gap * 2)

        let placed = WindowManager.destination(proposedRect: rightHalf, currentRect: window,
                                               isFixedSize: true, achievableSize: nil,
                                               visibleFrameOfScreen: visibleFrame, action: nil)

        XCTAssertEqual(placed.size, window.size)
        XCTAssertEqual(placed.maxX, rightHalf.maxX, accuracy: 0.5)
    }

    /// The size must never overshoot, on *any* curve including `.back`: a size overshoot is a
    /// real resize, so the app re-lays-out its content at a size it was never asked for — and near
    /// a window's maximum the WindowServer clamps it, so the frames that were supposed to settle
    /// back from the overshoot snap instead.
    ///
    /// Monotonicity is the other half. A size that has to come back down at the end is the same
    /// snap by another route, so it must only ever grow towards its target.
    func testSizeNeverOvershoots() {
        let start = CGRect(x: 0, y: 0, width: 100, height: 100)
        let end = CGRect(x: 800, y: 0, width: 400, height: 400)

        for easing in WindowAnimationEasing.allCases {
            var previous = start.size
            for step in 0...100 {
                let rect = AnimatedWindowMover.interpolate(from: start, to: end, progress: Double(step) / 100.0, easing: easing)

                XCTAssertLessThanOrEqual(rect.size.width, end.size.width, easing.name)
                XCTAssertLessThanOrEqual(rect.size.height, end.size.height, easing.name)
                XCTAssertGreaterThanOrEqual(rect.size.width, previous.width, easing.name)
                XCTAssertGreaterThanOrEqual(rect.size.height, previous.height, easing.name)

                previous = rect.size
            }
        }
    }

    /// The overshoot `.back` exists for still has to happen — on the origin. Pinning the size must
    /// not have flattened the curve itself, which is what `testOnlyBackOvershoots` asserts of
    /// `apply` and this asserts of the frames that reach the window.
    func testBackOvershootsThePositionOnly() {
        let start = CGRect(x: 0, y: 0, width: 100, height: 100)
        let end = CGRect(x: 800, y: 600, width: 400, height: 400)

        let frames = (0...100).map {
            AnimatedWindowMover.interpolate(from: start, to: end, progress: Double($0) / 100.0, easing: .back)
        }

        XCTAssertGreaterThan(frames.map(\.origin.x).max() ?? 0, end.origin.x, "back must still overshoot the origin")
        XCTAssertGreaterThan(frames.map(\.origin.y).max() ?? 0, end.origin.y)
        XCTAssertEqual(frames.map(\.size.width).max() ?? 0, end.size.width, accuracy: 0.001)
        XCTAssertEqual(frames.map(\.size.height).max() ?? 0, end.size.height, accuracy: 0.001)
    }

    /// Once the mean AX write costs more than a whole frame interval, the configured rate is
    /// already unreachable and further frames only queue IPC behind writes that overran. The
    /// animation gives up on the rate and lands the window instead.
    func testFrameBudgetGuardTripsOnlyWhenWritesOverrunTheInterval() {
        let sixtyFps = 1.0 / 60.0

        /// 5 ms mean, comfortably inside a 16.7 ms budget.
        XCTAssertFalse(AnimatedWindowMover.exceedsFrameBudget(frames: 4, writeTime: 0.020, frameInterval: sixtyFps))

        /// 25 ms mean, past it.
        XCTAssertTrue(AnimatedWindowMover.exceedsFrameBudget(frames: 4, writeTime: 0.100, frameInterval: sixtyFps))

        /// No measurement yet is not evidence of anything.
        XCTAssertFalse(AnimatedWindowMover.exceedsFrameBudget(frames: 0, writeTime: 0, frameInterval: sixtyFps))

        /// The same app at a rate it can actually service must not trip the guard — the guard is
        /// about the configured rate, not about the app being slow in absolute terms.
        XCTAssertFalse(AnimatedWindowMover.exceedsFrameBudget(frames: 4, writeTime: 0.100, frameInterval: 1.0 / 15.0))
    }
}

/// The invariant that was missing: `WindowManager.destination` predicts where the mover chain
/// leaves the window, and nothing in it may drift from what the chain actually does.
///
/// The placement decision itself lives in exactly one place — `BestEffortWindowMover.placement`,
/// which has the last word in both chains and which `destination` calls — so the only thing
/// `destination` has to *predict* rather than share is the size the window ends up at. These
/// fixtures therefore describe a window, not a size: its WindowServer constraints and whether the
/// action can resize it at all. Both sides are then derived from that independently — the answer
/// `achievableSize(for:)` would give, and the size the real window adopts when the chain writes to
/// it — and compared. The two divergences the audit found (the resize fallback, and the aligner's
/// no-op semantics changing under an upstream merge) would both fail here.
class DestinationMatchesTheMoverChainTests: XCTestCase {

    /// `screenFlipped` measures against the real main display, so the visible frame has to be that
    /// display's frame or the flip and the fixture disagree about where the bottom is.
    private var visibleFrame: CGRect { NSScreen.screens[0].frame }
    private var gap: CGFloat { CGFloat(Defaults.gapSize.value) }

    /// A window the WindowServer has an opinion about.
    private struct WindowModel {
        let name: String
        let rect: CGRect
        /// nil models a window whose constraints could not be read — a freshly opened one reports
        /// zeroes for the first seconds of its life. Only ever paired with a window that takes
        /// whatever it is asked for, because that is the assumption `destination` documents for
        /// the unknown case: fall back to what the movers would have written unaided.
        let minSize: CGSize?
        let maxSize: CGSize?
        /// The action cannot resize this window at all — `!isResizable()`, or a system dialog,
        /// which Rectangle forces down this path even when the WindowServer says otherwise.
        let isFixedSize: Bool

        /// What `AccessibilityElement.achievableSize(for:)` reports.
        func achievableSize(for requested: CGSize) -> CGSize? {
            guard let minSize, let maxSize else { return nil }
            return CGSize(width: min(max(requested.width, minSize.width), maxSize.width),
                          height: min(max(requested.height, minSize.height), maxSize.height))
        }

        /// The size the window really ends up at once the chain has written `requested`.
        ///
        /// A fixed-size window ignores the write entirely. Anything else obeys the same
        /// constraints the WindowServer reports, which is the premise the whole prediction rests
        /// on — if that were not true, `achievableSize` would be worthless.
        func sizeAfterWrite(of requested: CGSize) -> CGSize {
            if isFixedSize { return rect.size }
            return achievableSize(for: requested) ?? requested
        }
    }

    private var windows: [WindowModel] {
        [
            WindowModel(name: "freely resizable",
                        rect: CGRect(x: 100, y: 100, width: 600, height: 400),
                        minSize: CGSize(width: 100, height: 100), maxSize: CGSize(width: 6000, height: 6000),
                        isFixedSize: false),
            WindowModel(name: "freshly opened, constraints unreadable",
                        rect: CGRect(x: 100, y: 100, width: 600, height: 400),
                        minSize: nil, maxSize: nil,
                        isFixedSize: false),
            /// Settings: fixed width, resizable height. Not "fixed size" by `isResizable()`, so it
            /// goes down the standard chain — the case that used to drift on every repeat.
            WindowModel(name: "fixed width, resizable height",
                        rect: CGRect(x: 137, y: 200, width: 620, height: 300),
                        minSize: CGSize(width: 620, height: 200), maxSize: CGSize(width: 620, height: 6000),
                        isFixedSize: false),
            WindowModel(name: "cannot shrink below a floor",
                        rect: CGRect(x: 0, y: 0, width: 500, height: 400),
                        minSize: CGSize(width: 500, height: 400), maxSize: CGSize(width: 6000, height: 6000),
                        isFixedSize: false),
            WindowModel(name: "non-resizable",
                        rect: CGRect(x: 40, y: 60, width: 400, height: 300),
                        minSize: CGSize(width: 400, height: 300), maxSize: CGSize(width: 400, height: 300),
                        isFixedSize: true),
            /// The case the equivalence test was written to catch: Rectangle treats it as fixed
            /// size, so the chain never writes a size, but the WindowServer still reports it
            /// freely resizable. Predicting from the constraint query rather than from which chain
            /// will run aims the animation at a rect nothing ever writes.
            WindowModel(name: "system dialog the WindowServer calls resizable",
                        rect: CGRect(x: 40, y: 60, width: 400, height: 300),
                        minSize: CGSize(width: 100, height: 100), maxSize: CGSize(width: 6000, height: 6000),
                        isFixedSize: true),
            WindowModel(name: "fixed size, constraints unreadable",
                        rect: CGRect(x: 40, y: 60, width: 400, height: 300),
                        minSize: nil, maxSize: nil,
                        isFixedSize: true)
        ]
    }

    /// The proposed areas a calculation produces, gapped exactly as `applyGaps` leaves them.
    /// `maximizeHeight` is per-window because it proposes the window's own x and width.
    private func zones(for window: WindowModel) -> [(name: String, rect: CGRect)] {
        let frame = visibleFrame
        return [
            ("left half", CGRect(x: frame.minX + gap, y: frame.minY + gap,
                                 width: frame.width / 2 - gap * 2, height: frame.height - gap * 2)),
            ("right half", CGRect(x: frame.midX + gap, y: frame.minY + gap,
                                  width: frame.width / 2 - gap * 2, height: frame.height - gap * 2)),
            ("maximize", frame.insetBy(dx: gap, dy: gap)),
            ("centre third", CGRect(x: frame.minX + frame.width / 3, y: frame.minY + frame.height / 4,
                                    width: frame.width / 3, height: frame.height / 2)),
            ("maximize height", CGRect(x: window.rect.minX, y: frame.minY + gap,
                                       width: window.rect.width, height: frame.height - gap * 2))
        ]
    }

    func testDestinationEqualsWhatTheMoverChainProduces() {
        var combinations = 0

        for window in windows {
            /// A window outside its own reported constraints is not a window that can exist, and
            /// the prediction is not expected to hold for one.
            if let minSize = window.minSize, let maxSize = window.maxSize {
                XCTAssertTrue((minSize.width...maxSize.width).contains(window.rect.width)
                              && (minSize.height...maxSize.height).contains(window.rect.height),
                              "unphysical fixture: \(window.name)")
            }

            for zone in zones(for: window) {
                let predicted = WindowManager.destination(proposedRect: zone.rect,
                                                          currentRect: window.rect,
                                                          isFixedSize: window.isFixedSize,
                                                          achievableSize: window.achievableSize(for: zone.rect.size),
                                                          visibleFrameOfScreen: visibleFrame,
                                                          action: nil)

                /// What the chain leaves behind: whatever size the window took, placed by the one
                /// implementation of the placement decision.
                let actual = BestEffortWindowMover.placement(size: window.sizeAfterWrite(of: zone.rect.size),
                                                             in: zone.rect,
                                                             visibleFrameOfScreen: visibleFrame,
                                                             action: nil)

                XCTAssertEqual(predicted, actual, "\(window.name) → \(zone.name)")
                combinations += 1
            }
        }

        XCTAssertGreaterThanOrEqual(combinations, 12, "the matrix is the point of this test")
    }

    /// `placement` is only interchangeable with what the chain used to do because aligning a
    /// window to an area of exactly its own length is a no-op that returns the area's origin. That
    /// is load-bearing — the audit records an upstream merge silently breaking it — so it is
    /// asserted directly rather than left implicit in the equivalence above.
    func testAligningToAnAreaOfTheSameSizeIsANoOp() {
        for zone in zones(for: windows[0]) {
            let aligned = CenteringFixedSizedWindowMover.aligned(zone.rect, in: zone.rect,
                                                                 visibleFrameOfScreen: visibleFrame)
            XCTAssertEqual(aligned.origin.x, zone.rect.origin.x, accuracy: 0.5, zone.name)
            XCTAssertEqual(aligned.origin.y, zone.rect.origin.y, accuracy: 0.5, zone.name)
        }
    }
}


/// The rect `fillRest` gives the last selected window. Pure geometry, so no screens, no
/// accessibility, no app.
class FillRestGeometryTests: XCTestCase {

    private let visibleFrame = CGRect(x: 0, y: 0, width: 1600, height: 1000)
    private let minSize = CGSize(width: 400, height: 250)
    private let rightHalf = CGRect(x: 800, y: 0, width: 800, height: 1000)

    private func fill(_ anchor: CGRect, gap: CGFloat = 0) -> CGRect? {
        MultiWindowManager.fillRect(anchor: anchor, visibleFrame: visibleFrame,
                                    gapSize: gap, minSize: minSize)
    }

    /// Beside a right half, the fill must land exactly where a real left-half action would put it.
    /// This is the test that pins the gap convention to the rest of the app.
    func testFillingBesideARightHalfMatchesTheLeftHalf() {
        let leftHalf = GapCalculation.applyGaps(CGRect(x: 0, y: 0, width: 800, height: 1000),
                                                sharedEdges: .right, gapSize: 10)
        XCTAssertEqual(fill(rightHalf, gap: 10), leftHalf)
        XCTAssertEqual(fill(rightHalf), CGRect(x: 0, y: 0, width: 800, height: 1000))
    }

    /// A third leaves two thirds, and the fill takes all of it.
    func testFillingBesideAThirdTakesTheOtherTwoThirds() {
        let firstThird = CGRect(x: 0, y: 0, width: 533, height: 1000)
        XCTAssertEqual(fill(firstThird), CGRect(x: 533, y: 0, width: 1067, height: 1000))
    }

    /// A band, not the exact complement: one window cannot be an L, so a corner anchor gives up
    /// the opposite quarter and the fill takes the larger leg.
    func testCornerAnchorFillsTheLargerLeg() {
        let corner = CGRect(x: 0, y: 0, width: 800, height: 500)
        XCTAssertEqual(fill(corner), CGRect(x: 800, y: 0, width: 800, height: 1000))
    }

    /// A window floating clear of every edge still has usable space beside it.
    func testFloatingAnchorFillsTheLargerSideBand() {
        let floating = CGRect(x: 600, y: 300, width: 400, height: 400)
        XCTAssertEqual(fill(floating), CGRect(x: 0, y: 0, width: 600, height: 1000))
    }

    /// A maximized window leaves nothing, so nothing moves.
    func testMaximizedAnchorRefuses() {
        XCTAssertNil(fill(visibleFrame))
    }

    /// Refusal is about size, not shape: when every leftover band is under the minimum, nothing
    /// moves rather than a window being squeezed into a sliver.
    func testAnchorLeavingOnlySliversRefuses() {
        XCTAssertNil(fill(CGRect(x: 200, y: 200, width: 1200, height: 600)))
    }

    /// A band too narrow to use is skipped in favour of one that is usable, so a hand-dragged
    /// anchor works the same way as one an action placed.
    func testUnusableBandsAreSkipped() {
        XCTAssertEqual(fill(CGRect(x: 137, y: 0, width: 663, height: 1000)),
                       CGRect(x: 800, y: 0, width: 800, height: 1000))
    }

    /// Same input, same output. This is what makes a second press a no-op.
    func testTheResultIsDeterministic() {
        XCTAssertEqual(fill(rightHalf, gap: 8), fill(rightHalf, gap: 8))
    }

    /// The minimum size is a fraction of the visible frame, as the rest of the app defines it.
    func testMinimumWindowSizeFollowsTheAppConvention() {
        let saved = (Defaults.minimumWindowWidth.value, Defaults.minimumWindowHeight.value)
        defer {
            Defaults.minimumWindowWidth.value = saved.0
            Defaults.minimumWindowHeight.value = saved.1
        }

        Defaults.minimumWindowWidth.value = 0
        Defaults.minimumWindowHeight.value = 0
        XCTAssertEqual(MultiWindowManager.minimumWindowSize(in: visibleFrame),
                       CGSize(width: 400, height: 250), "out of range falls back to a quarter")

        Defaults.minimumWindowWidth.value = 0.5
        Defaults.minimumWindowHeight.value = 0.5
        XCTAssertEqual(MultiWindowManager.minimumWindowSize(in: visibleFrame),
                       CGSize(width: 800, height: 500))
    }
}
