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

    /// Where a fixed-size window ends up: its own size, centered in the proposed area.
    /// Shared with `WindowManager`, which has to know the real destination to animate towards it —
    /// the proposed rect is not where the window lands.
    static func centered(_ currentWindowRect: CGRect, in windowRect: CGRect) -> CGRect {
        var adjustedWindowRect: CGRect = currentWindowRect

        if currentWindowRect.size.width != windowRect.width {
            adjustedWindowRect.origin.x = round((windowRect.width - currentWindowRect.width) / 2.0) + windowRect.minX
        }

        if currentWindowRect.size.height != windowRect.height {
            adjustedWindowRect.origin.y = round((windowRect.height - currentWindowRect.height) / 2.0) + windowRect.minY
        }

        return adjustedWindowRect
    }

    func moveWindowRect(_ windowRect: CGRect, frameOfScreen: CGRect, visibleFrameOfScreen: CGRect, frontmostWindowElement: AccessibilityElement?, action: WindowAction?) {
        guard let currentWindowRect: CGRect = frontmostWindowElement?.frame else { return }

        let adjustedWindowRect = Self.centered(currentWindowRect, in: windowRect)

        if !adjustedWindowRect.equalTo(currentWindowRect) {
            frontmostWindowElement?.setFrame(adjustedWindowRect)
        }
    }
}
