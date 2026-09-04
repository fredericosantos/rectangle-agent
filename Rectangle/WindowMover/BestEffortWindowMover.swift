//
//  BestEffortWindowMover.swift
//  Rectangle, Ported from Spectacle
//
//  Created by Ryan Hanson on 6/13/19.
//  Copyright © 2019 Ryan Hanson. All rights reserved.
//

import Foundation

/**
 * After a window has been moved and resized, if the window could not be resized small enough to fit the intended size, then some of the window may appear off the screen. The BestEffortWindowMover will move the window so that it fits entirely on the screen.
 */

class BestEffortWindowMover: WindowMover {


    /// Pulls a window back inside the screen area, honouring the configured gap.
    ///
    /// Shared with `WindowManager`: the animation has to travel to the position this would
    /// produce, or the clamp fires after the animation and the window visibly snaps.
    /// Returns the rect unchanged when the action is allowed to extend past the screen.
    static func clamped(_ windowRect: CGRect, to visibleFrameOfScreen: CGRect, action: WindowAction?) -> CGRect {
        if action?.allowedToExtendOutsideCurrentScreenArea == true && !NSScreen.screensHaveSeparateSpaces {
            return windowRect
        }

        var adjustedWindowRect: CGRect = windowRect

        if adjustedWindowRect.minX < visibleFrameOfScreen.minX {

            adjustedWindowRect.origin.x = visibleFrameOfScreen.minX

        } else if adjustedWindowRect.minX + adjustedWindowRect.width > visibleFrameOfScreen.minX + visibleFrameOfScreen.width {

            adjustedWindowRect.origin.x = visibleFrameOfScreen.minX + visibleFrameOfScreen.width - (adjustedWindowRect.width) - CGFloat(Defaults.gapSize.value)
        }

        adjustedWindowRect = adjustedWindowRect.screenFlipped
        if adjustedWindowRect.minY < visibleFrameOfScreen.minY {

            adjustedWindowRect.origin.y = visibleFrameOfScreen.minY

        } else if adjustedWindowRect.minY + adjustedWindowRect.height > visibleFrameOfScreen.minY + visibleFrameOfScreen.height {

            adjustedWindowRect.origin.y = visibleFrameOfScreen.minY + visibleFrameOfScreen.height - (adjustedWindowRect.height) - CGFloat(Defaults.gapSize.value)
        }

        return adjustedWindowRect.screenFlipped
    }

    /// Where a window of `size` comes to rest when the chain is asked to put it in `windowRect`.
    ///
    /// The single implementation of the placement decision. Whichever chain ran, this mover has
    /// the last word, so this is the whole answer: align the size the window actually took to the
    /// edge the proposed area points at, then pull it back on screen. `WindowManager.destination`
    /// calls it to aim the animation, and `moveWindowRect` calls it to perform the move — the two
    /// cannot disagree because there is only one of them.
    ///
    /// The alignment is unconditional. It handles both the window that took the size it was asked
    /// for — where it resolves to the proposed origin, since an area and a window of equal length
    /// align to the same place on every branch — and the window that did not, which was placed by
    /// an origin computed for a width or height it never adopted and has to be re-anchored to the
    /// edge the action pointed at, exactly as a fully fixed-size window would be.
    ///
    /// That second case includes an app resisting resize on only one axis — Settings is
    /// fixed-width but resizable vertically — which is not "fixed size" by `isResizable()` and so
    /// comes through here rather than the fixed-size chain. Without the re-anchor it drifts on
    /// every repeat of a right-side action, chasing the 1/2, 2/3 and 1/3 origins while keeping one
    /// width.
    static func placement(size: CGSize, in windowRect: CGRect, visibleFrameOfScreen: CGRect, action: WindowAction?) -> CGRect {
        var sizedRect = windowRect
        sizedRect.size = size

        let aligned = CenteringFixedSizedWindowMover.aligned(sizedRect, in: windowRect,
                                                             visibleFrameOfScreen: visibleFrameOfScreen)
        return clamped(aligned, to: visibleFrameOfScreen, action: action)
    }

    func moveWindowRect(_ windowRect: CGRect, frameOfScreen: CGRect, visibleFrameOfScreen: CGRect, frontmostWindowElement: AccessibilityElement?, action: WindowAction?) {
        guard let currentWindowRect: CGRect = frontmostWindowElement?.frame else { return }

        let adjustedWindowRect = Self.placement(size: currentWindowRect.size, in: windowRect,
                                                visibleFrameOfScreen: visibleFrameOfScreen, action: action)

        if !currentWindowRect.equalTo(adjustedWindowRect) {
            frontmostWindowElement?.setFrame(adjustedWindowRect)
        }
    }
}
