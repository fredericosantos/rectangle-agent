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

    /// Windows observed refusing a requested size.
    ///
    /// There is no per-axis resizability in the Accessibility API — `kAXSizeAttribute` is settable
    /// or it isn't — so the only way to learn that an app pins one axis is to ask and see what
    /// came back. `WindowManager` needs that up front, to animate towards where the window will
    /// really end up rather than towards a proposed rect it will never occupy.
    ///
    /// The first action on such a window still misjudges its target; every one after is right.
    ///
    /// ponytail: unbounded set, one entry per stubborn window. Swap for an LRU if a long session
    /// ever accumulates enough to matter.
    private static var resizeRefusingWindows: Set<CGWindowID> = []

    static func refusesResize(_ windowId: CGWindowID) -> Bool {
        resizeRefusingWindows.contains(windowId)
    }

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

        var adjustedWindowRect = currentWindowRect

        /// The window did not end up the size it was asked for, so it was placed by an origin that
        /// assumed a width or height it never took. Re-anchor it to the edge the action pointed
        /// at, exactly as a fully fixed-size window would be.
        ///
        /// An app that resists resizing on only one axis — Settings is fixed-width but resizable
        /// vertically — is not "fixed size" by `isResizable()`, so it comes through here rather
        /// than the fixed-size chain. Without this it drifts on every repeat of a right-side
        /// action, chasing the 1/2, 2/3 and 1/3 origins while keeping the same width. The axis
        /// that did take the requested size re-aligns to the same place it already occupies, so
        /// applying both is harmless.
        if currentWindowRect.size != windowRect.size {
            adjustedWindowRect = CenteringFixedSizedWindowMover.aligned(currentWindowRect, in: windowRect,
                                                                       visibleFrameOfScreen: visibleFrameOfScreen)
            if let windowId = frontmostWindowElement?.getWindowId() {
                Self.resizeRefusingWindows.insert(windowId)
            }
        } else if let windowId = frontmostWindowElement?.getWindowId() {
            /// It resized this time — a window can become resizable again (full screen exit,
            /// a document swap), and a stale entry would leave the animation aiming short.
            Self.resizeRefusingWindows.remove(windowId)
        }

        adjustedWindowRect = Self.clamped(adjustedWindowRect, to: visibleFrameOfScreen, action: action)

        if !currentWindowRect.equalTo(adjustedWindowRect) {
            frontmostWindowElement?.setFrame(adjustedWindowRect)
        }
    }
}
