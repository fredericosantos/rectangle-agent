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

    func moveWindowRect(_ windowRect: CGRect, frameOfScreen: CGRect, visibleFrameOfScreen: CGRect, frontmostWindowElement: AccessibilityElement?, action: WindowAction?) {
        guard let currentWindowRect: CGRect = frontmostWindowElement?.frame else { return }

        let adjustedWindowRect = Self.clamped(currentWindowRect, to: visibleFrameOfScreen, action: action)

        if !currentWindowRect.equalTo(adjustedWindowRect) {
            frontmostWindowElement?.setFrame(adjustedWindowRect)
        }
    }
}
