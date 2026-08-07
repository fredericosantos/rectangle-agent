//
//  CenteringFixedSizedWindowMover.swift
//  Rectangle
//
//  Created by Ryan Hanson on 1/14/20.
//  Copyright © 2020 Ryan Hanson. All rights reserved.
//

import Foundation

/**
    If the window is fixed size, center it in the proposed window area
 */

class CenteringFixedSizedWindowMover: WindowMover {

    /// Where a fixed-size window ends up: its own size, positioned inside the proposed area.
    ///
    /// Centering is wrong whenever that area is anchored to a screen edge — sending a
    /// non-resizable window to the right half should put it against the right edge, not floating
    /// in the middle of that half. So each axis aligns to whichever edge of the visible frame the
    /// proposed area is against, and centers only when the area spans both edges (maximize) or
    /// reaches neither (a centering action).
    ///
    /// Aligning to the area's own edges is also what makes the configured gap hold: `applyGaps`
    /// has already inset it into that rect, whereas a window wider than the area overflows it
    /// symmetrically when centered and loses the gap on both sides at once.
    ///
    /// Shared with `WindowManager`, which needs the real destination to animate towards — the
    /// proposed rect is not where a fixed-size window lands.
    static func aligned(_ currentWindowRect: CGRect, in windowRect: CGRect, visibleFrameOfScreen: CGRect) -> CGRect {
        var adjustedWindowRect: CGRect = currentWindowRect

        /// x is the same in accessibility (top-left) and screen (bottom-left) coordinates.
        adjustedWindowRect.origin.x = alignedOrigin(length: currentWindowRect.width,
                                                    areaMin: windowRect.minX, areaMax: windowRect.maxX,
                                                    frameMin: visibleFrameOfScreen.minX,
                                                    frameMax: visibleFrameOfScreen.maxX)

        /// y is not, so compare against the visible frame with the rect flipped, as the rest of
        /// the movers do.
        var flippedWindowRect = adjustedWindowRect.screenFlipped
        let flippedArea = windowRect.screenFlipped
        flippedWindowRect.origin.y = alignedOrigin(length: flippedWindowRect.height,
                                                   areaMin: flippedArea.minY, areaMax: flippedArea.maxY,
                                                   frameMin: visibleFrameOfScreen.minY,
                                                   frameMax: visibleFrameOfScreen.maxY)

        return flippedWindowRect.screenFlipped
    }

    private static func alignedOrigin(length: CGFloat,
                                      areaMin: CGFloat, areaMax: CGFloat,
                                      frameMin: CGFloat, frameMax: CGFloat) -> CGFloat {
        /// The proposed area already sits `gapSize` inside the visible frame, so "against an
        /// edge" has to allow for exactly that much daylight.
        let tolerance = CGFloat(Defaults.gapSize.value) + 1
        let againstMin = areaMin <= frameMin + tolerance
        let againstMax = areaMax >= frameMax - tolerance

        if againstMin && !againstMax { return areaMin }
        if againstMax && !againstMin { return areaMax - length }

        return round((areaMax - areaMin - length) / 2.0) + areaMin
    }

    func moveWindowRect(_ windowRect: CGRect, frameOfScreen: CGRect, visibleFrameOfScreen: CGRect, frontmostWindowElement: AccessibilityElement?, action: WindowAction?) {
        guard let currentWindowRect: CGRect = frontmostWindowElement?.frame else { return }

        let adjustedWindowRect = Self.aligned(currentWindowRect, in: windowRect, visibleFrameOfScreen: visibleFrameOfScreen)

        if !adjustedWindowRect.equalTo(currentWindowRect) {
            frontmostWindowElement?.setFrame(adjustedWindowRect)
        }
    }
}
