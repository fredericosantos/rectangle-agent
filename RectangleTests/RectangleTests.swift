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

    /// The size must never overshoot: a size overshoot is a real resize, so the app re-lays-out
    /// its content at a size it was never asked for.
    func testSizeNeverOvershoots() {
        let start = CGRect(x: 0, y: 0, width: 100, height: 100)
        let end = CGRect(x: 800, y: 0, width: 400, height: 400)

        for step in 0...100 {
            let rect = AnimatedWindowMover.interpolate(from: start, to: end, progress: Double(step) / 100.0, easing: .quadratic)
            XCTAssertLessThanOrEqual(rect.size.width, end.size.width)
            XCTAssertLessThanOrEqual(rect.size.height, end.size.height)
        }
    }
}
