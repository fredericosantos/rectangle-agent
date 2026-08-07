//
//  RectangleTests.swift
//  RectangleTests
//
//  Created by Ryan Hanson on 6/11/19.
//  Copyright © 2019 Ryan Hanson. All rights reserved.
//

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

    /// The animation interpolates on eased progress, so both ends have to land exactly —
    /// a start that isn't the start pops, and an end that isn't the end leaves the window
    /// off-target for the authoritative move to correct visibly.
    func testEasingIsPinnedAtBothEnds() {
        XCTAssertEqual(AnimatedWindowMover.easeOutQuint(0), 0, accuracy: 1e-12)
        XCTAssertEqual(AnimatedWindowMover.easeOutQuint(1), 1, accuracy: 1e-12)
    }

    /// Ease-*out*: most of the distance is covered early.
    func testEasingDeceleratesAndIsMonotonic() {
        XCTAssertGreaterThan(AnimatedWindowMover.easeOutQuint(0.5), 0.5)

        var previous = -1.0
        for step in 0...20 {
            let value = AnimatedWindowMover.easeOutQuint(Double(step) / 20.0)
            XCTAssertGreaterThan(value, previous)
            previous = value
        }
    }

    func testInterpolateHitsBothEndpoints() {
        let start = CGRect(x: 0, y: 0, width: 100, height: 100)
        let end = CGRect(x: 500, y: 300, width: 400, height: 200)

        XCTAssertEqual(AnimatedWindowMover.interpolate(from: start, to: end, progress: 0), start)
        XCTAssertEqual(AnimatedWindowMover.interpolate(from: start, to: end, progress: 1), end)
    }

    /// The origin is bounced, so mid-flight it may sit on or past the target — only the size is
    /// bounded. Both must have left the start.
    func testInterpolateMovesAllFourComponents() {
        let start = CGRect(x: 0, y: 0, width: 100, height: 100)
        let end = CGRect(x: 500, y: 300, width: 400, height: 200)
        let mid = AnimatedWindowMover.interpolate(from: start, to: end, progress: 0.5)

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
        let mid = AnimatedWindowMover.interpolate(from: start, to: end, progress: 0.5)

        XCTAssertLessThan(mid.origin.x, 500)
        XCTAssertLessThan(mid.origin.y, 300)

        XCTAssertLessThan(mid.size.width, 400)
        XCTAssertGreaterThan(mid.size.width, 100)
    }

    /// The bounce must overshoot the target and come back, and must still land exactly on it —
    /// an end that isn't the end leaves the window visibly off-target.
    func testEaseOutBackOvershootsThenSettles() {
        XCTAssertEqual(AnimatedWindowMover.easeOutBack(0), 0, accuracy: 1e-12)
        XCTAssertEqual(AnimatedWindowMover.easeOutBack(1), 1, accuracy: 1e-12)

        /// Sampled finely: the peak sits near t = 0.63 and a coarse sweep would understate it.
        let peak = (1...999).map { AnimatedWindowMover.easeOutBack(Double($0) / 1000.0) }.max() ?? 0
        XCTAssertEqual(peak - 1.0, 0.05, accuracy: 0.003, "bounce should overshoot ~5% of travel")
    }

    /// `WindowManager.animationTarget` and `CenteringFixedSizedWindowMover` both depend on this
    /// producing the same rect — if they disagree, a fixed-size window animates to one place and
    /// lands in another.
    func testFixedSizeWindowCentersInProposedRect() {
        let window = CGRect(x: 0, y: 0, width: 400, height: 300)
        let proposed = CGRect(x: 1000, y: 500, width: 800, height: 700)

        let centered = CenteringFixedSizedWindowMover.centered(window, in: proposed)

        XCTAssertEqual(centered.size, window.size, "a fixed-size window must keep its size")
        XCTAssertEqual(centered.midX, proposed.midX, accuracy: 0.5)
        XCTAssertEqual(centered.midY, proposed.midY, accuracy: 0.5)
    }

    /// A window already the width of the proposed area keeps its x — the mover only recentres the
    /// axes whose dimension differs.
    func testFixedSizeWindowLeavesMatchingAxisAlone() {
        let window = CGRect(x: 42, y: 0, width: 800, height: 300)
        let proposed = CGRect(x: 1000, y: 500, width: 800, height: 700)

        let centered = CenteringFixedSizedWindowMover.centered(window, in: proposed)

        XCTAssertEqual(centered.origin.x, 42)
        XCTAssertEqual(centered.midY, proposed.midY, accuracy: 0.5)
    }

    /// The size must never overshoot: a size overshoot is a real resize, so the app re-lays-out
    /// its content at a size it was never asked for.
    func testSizeNeverOvershoots() {
        let start = CGRect(x: 0, y: 0, width: 100, height: 100)
        let end = CGRect(x: 800, y: 0, width: 400, height: 400)

        for step in 0...100 {
            let rect = AnimatedWindowMover.interpolate(from: start, to: end, progress: Double(step) / 100.0)
            XCTAssertLessThanOrEqual(rect.size.width, end.size.width)
            XCTAssertLessThanOrEqual(rect.size.height, end.size.height)
        }
    }
}
