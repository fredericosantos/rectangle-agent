//
//  MultiWindowManager.swift
//  Rectangle
//
//  Created by Mikhail (Dirondin) Polubisok on 2/20/22.
//  Copyright © 2021 Ryan Hanson. All rights reserved.
//

import Cocoa
import MASShortcut

class MultiWindowManager {

    /// These actions deliberately do not animate, unlike the single-window ones.
    ///
    /// They move every window on the screen at once, and each animated frame is a synchronous
    /// Accessibility write into the owning app. N windows multiply the per-frame write cost by N
    /// on one run loop, so `AnimatedWindowMover`'s frame-budget guard would trip on the first
    /// frame and collapse the whole thing back to a snap — after paying for the attempt. The
    /// animation would also fight `cascadeWindow`, which calls `bringToFront` immediately after
    /// `setFrame` to build up the z-order: deferring the frame write to an animation's completion
    /// while the ordering runs ahead of it scrambles the stack the cascade is constructing.
    ///
    /// There is no shared per-window move to hang it off either — `tileWindow`, `cascadeWindow`,
    /// `ReverseAllManager` and `TodoManager.moveAll` each compute a rect inline and write it.
    static func execute(parameters: ExecutionParameters) -> Bool {
        // TODO: Protocol and factory for all multi-window positioning algorithms
        switch parameters.action {
        case .reverseAll:
            ReverseAllManager.reverseAll(windowElement: parameters.windowElement)
            return true
        case .tileAll:
            tileAllWindowsOnScreen(windowElement: parameters.windowElement)
            return true
        case .cascadeAll:
            cascadeAllWindowsOnScreen(windowElement: parameters.windowElement)
            return true
        case .cascadeActiveApp:
            cascadeActiveAppWindowsOnScreen(windowElement: parameters.windowElement)
            return true
        case .fillRest:
            fillRestWithLastSelectedWindow(windowElement: parameters.windowElement)
            return true
        default:
            return false
        }
    }

    private static func allWindowsOnScreen(windowElement: AccessibilityElement? = nil, sortByPID: Bool = false) -> (screens: UsableScreens, windows: [AccessibilityElement])? {
        guard let windowElement = windowElement ?? AccessibilityElement.getFrontWindowElement(),
              let screens = ScreenDetection().detectScreens(using: windowElement)
        else {
            NSSound.beep()
            Logger.log("Can't detect screen for multiple windows")
            return nil
        }

        /// Built from the CoreGraphics on-screen list rather than `getAllWindowElements`, which
        /// asks each application for *every* window it owns and so returns windows on other
        /// Spaces. Moving those is invisible until the user switches Space, which is the worst
        /// failure mode these actions have, and they all shared it. The same snapshot also drops
        /// the Dock, desktop widgets and minimised windows without an accessibility read.
        var windows = visibleCandidates(on: screens.currentScreen, screensOrdered: screens.screensOrdered)
            .filter { candidate in
                if Defaults.todo.userEnabled, TodoManager.isTodoWindow(candidate.element) { return false }
                return candidate.element.isWindow == true
                    && candidate.element.isSheet != true
                    && candidate.element.isSystemDialog != true
            }
        if sortByPID {
            windows.sort { $0.element.pid ?? pid_t(0) > $1.element.pid ?? pid_t(0) }
        }

        return (screens, windows.map { $0.element })
    }

    static func tileAllWindowsOnScreen(windowElement: AccessibilityElement? = nil) {
        guard let (screens, windows) = allWindowsOnScreen(windowElement: windowElement, sortByPID: true) else {
            return
        }

        let screenFrame = screens.currentScreen.adjustedVisibleFrame().screenFlipped
        let count = windows.count

        let columns = Int(ceil(sqrt(CGFloat(count))))
        let rows = Int(ceil(CGFloat(count) / CGFloat(columns)))
        let size = CGSize(width: (screenFrame.maxX - screenFrame.minX) / CGFloat(columns), height: (screenFrame.maxY - screenFrame.minY) / CGFloat(rows))

        for (ind, w) in windows.enumerated() {
            let column = ind % Int(columns)
            let row = ind / Int(columns)
            tileWindow(w, screenFrame: screenFrame, size: size, column: column, row: row)
        }
    }

    private static func tileWindow(_ w: AccessibilityElement, screenFrame: CGRect, size: CGSize, column: Int, row: Int) {
        var rect = w.frame

        // TODO: save previous position in history

        rect.origin.x = screenFrame.origin.x + size.width * CGFloat(column)
        rect.origin.y = screenFrame.origin.y + size.height * CGFloat(row)
        rect.size = size

        w.setFrame(rect)
    }

    static func cascadeAllWindowsOnScreen(windowElement: AccessibilityElement? = nil) {
        guard let (screens, windows) = allWindowsOnScreen(windowElement: windowElement, sortByPID: true) else {
            return
        }

        let screenFrame = screens.currentScreen.adjustedVisibleFrame().screenFlipped

        let delta = CGFloat(Defaults.cascadeAllDeltaSize.value)

        for (ind, w) in windows.enumerated() {
            cascadeWindow(w, screenFrame: screenFrame, delta: delta, index: ind)
        }
    }

    private struct CascadeActiveAppParameters {
        let right: Bool
        let bottom: Bool
        let numWindows: Int
        let size: CGSize

        init(windowFrame: CGRect, screenFrame: CGRect, numWindows: Int, size: CGSize, delta: CGFloat) {
            right = windowFrame.midX > screenFrame.midX
            bottom = windowFrame.midY > screenFrame.midY
            self.numWindows = numWindows
            let maxSize = CGSize(width: screenFrame.width - CGFloat(numWindows - 1) * delta, height: screenFrame.height - CGFloat(numWindows - 1) * delta)
            self.size = CGSize(width: min(size.width, maxSize.width), height: min(size.height, maxSize.height))
        }
    }

    static func cascadeActiveAppWindowsOnScreen(windowElement: AccessibilityElement? = nil) {
        guard let (screens, windows) = allWindowsOnScreen(windowElement: windowElement, sortByPID: true),
              let frontWindowElement = AccessibilityElement.getFrontWindowElement()
        else {
            return
        }

        let screenFrame = screens.currentScreen.adjustedVisibleFrame().screenFlipped

        let delta = CGFloat(Defaults.cascadeAllDeltaSize.value)

        // keep windows with a pid equal to the front window's pid
        var filtered = windows.filter(hasFrontWindowPid(_:))

        // parameters for cascading active app windows
        var cascadeParameters: CascadeActiveAppParameters?

        if let first = filtered.first {
            // move the first to become the last (top)
            filtered.append(filtered.removeFirst())
            // set up parameters
            cascadeParameters = CascadeActiveAppParameters(windowFrame: first.frame, screenFrame: screenFrame, numWindows: filtered.count, size: first.size!, delta: delta)
        }

        // cascade the filtered windows
        for (ind, w) in filtered.enumerated() {
            cascadeWindow(w, screenFrame: screenFrame, delta: delta, index: ind, cascadeParameters: cascadeParameters)
        }

        // return true for a w pid equal to the front window's pid
        func hasFrontWindowPid(_ w: AccessibilityElement) -> Bool {
            return w.pid == frontWindowElement.pid
        }
    }

    private static func cascadeWindow(_ w: AccessibilityElement, screenFrame: CGRect, delta: CGFloat, index: Int, cascadeParameters: CascadeActiveAppParameters? = nil) {
        var rect = w.frame

        // TODO: save previous position in history

        rect.origin.x = screenFrame.origin.x + delta * CGFloat(index)
        rect.origin.y = screenFrame.origin.y + delta * CGFloat(index)

        if let cascadeParameters {
            rect.size.width = cascadeParameters.size.width
            rect.size.height = cascadeParameters.size.height

            if cascadeParameters.right {
                rect.origin.x = screenFrame.origin.x + screenFrame.size.width - cascadeParameters.size.width - delta * CGFloat(index)
            }
            if cascadeParameters.bottom {
                rect.origin.y = screenFrame.origin.y + screenFrame.size.height - cascadeParameters.size.height - delta * CGFloat(cascadeParameters.numWindows - 1 - index)
            }
        }

        w.setFrame(rect)
        w.bringToFront()
    }

    // MARK: - Organize the rest of the windows around the focused one

    /// Owners whose "windows" nobody wants arranged. The level check below catches most of them;
    /// this catches the rest, and matches the predicate `getWindowElementUnderCursor` already uses.
    private static let excludedProcessNames: Set<String> = ["Dock", "WindowManager", "Notification Center"]

    /// A window that survived filtering, with its id and frame already in hand.
    ///
    /// The id is resolved during planning and never again. `getWindowId()` falls back to matching
    /// pid and frame against a list cached for 100 ms, so once frames are being written that
    /// fallback can answer with a *different* window's id — which would then be recorded as the
    /// restore rect for a window that was never touched.
    private struct Candidate {
        let element: AccessibilityElement
        let id: CGWindowID
        let frame: CGRect
    }

    /// The smallest a window may be made, as the rest of the app defines it: a fraction of the
    /// visible frame, a quarter by default, ignoring out-of-range values. Same convention as
    /// `ChangeWindowDimensionCalculation`, which owns it for single-window resizes.
    static func minimumWindowSize(in visibleFrame: CGRect) -> CGSize {
        func fraction(_ value: Float) -> CGFloat {
            (value <= 0 || value > 1) ? 0.25 : CGFloat(value)
        }
        return CGSize(width: floor(visibleFrame.width * fraction(Defaults.minimumWindowWidth.value)),
                      height: floor(visibleFrame.height * fraction(Defaults.minimumWindowHeight.value)))
    }

    /// The exact complement of `anchor` inside `visibleFrame`, as disjoint rectangles.
    ///
    /// At most four: the full-height bands left and right of the anchor, and the strips above and
    /// below it within the anchor's own column. One band for a half or a third, two for a corner,
    /// four for a window floating clear of every edge. Because their union is exactly the free
    /// space, nothing downstream has to reason about L shapes — each band is filled as its own
    /// grid, and a band too small to hold a window at the minimum size is simply dropped.
    private static func freeBands(around anchor: CGRect, in visibleFrame: CGRect) -> [CGRect] {
        let clipped = anchor.intersection(visibleFrame)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return [visibleFrame] }

        return [
            CGRect(x: visibleFrame.minX, y: visibleFrame.minY,
                   width: clipped.minX - visibleFrame.minX, height: visibleFrame.height),
            CGRect(x: clipped.maxX, y: visibleFrame.minY,
                   width: visibleFrame.maxX - clipped.maxX, height: visibleFrame.height),
            CGRect(x: clipped.minX, y: visibleFrame.minY,
                   width: clipped.width, height: clipped.minY - visibleFrame.minY),
            CGRect(x: clipped.minX, y: clipped.maxY,
                   width: clipped.width, height: visibleFrame.maxY - clipped.maxY)
        ].filter { $0.width >= 1 && $0.height >= 1 }
    }

    /// Which of a cell's edges do not lie on the visible frame's boundary, and therefore abut
    /// something else — another cell, or the anchor. `GapCalculation` gives those half a gap, so
    /// two abutting cells contribute a full one between them while a screen edge keeps the whole.
    private static func sharedEdges(of rect: CGRect, in visibleFrame: CGRect) -> Edge {
        var edges: Edge = .none
        if rect.minX > visibleFrame.minX + 1 { edges.insert(.left) }
        if rect.maxX < visibleFrame.maxX - 1 { edges.insert(.right) }
        if rect.minY > visibleFrame.minY + 1 { edges.insert(.bottom) }
        if rect.maxY < visibleFrame.maxY - 1 { edges.insert(.top) }
        return edges
    }

    /// The rect a single window should take to fill what `anchor` leaves free: the largest of the
    /// disjoint bands around it, with gaps applied. Pure, and the only place the layout is decided.
    ///
    /// The largest band rather than the exact complement, because one window cannot be an L. For a
    /// half, a third or any full-width or full-height band they are the same thing; for a corner
    /// anchor the opposite quarter is left empty, which is the honest outcome for one window.
    ///
    /// Returns nil when nothing is left that clears `minSize`, and the caller then moves nothing.
    ///
    /// Coordinates are whatever space the caller is in, since every operation here is symmetric in
    /// y; `.bottom` and `.top` mean the low-y and high-y edges. The callers work in accessibility
    /// coordinates, as the other multi-window actions do.
    static func fillRect(anchor: CGRect,
                         visibleFrame: CGRect,
                         gapSize: CGFloat,
                         minSize: CGSize) -> CGRect? {
        guard let band = freeBands(around: anchor, in: visibleFrame)
            .filter({ $0.width >= minSize.width && $0.height >= minSize.height })
            .max(by: { $0.width * $0.height < $1.width * $1.height })
        else { return nil }

        return GapCalculation.applyGaps(band, sharedEdges: sharedEdges(of: band, in: visibleFrame),
                                        gapSize: Float(gapSize))
    }

    /// Windows the user can actually see on `screen`, cheapest checks first.
    ///
    /// The CoreGraphics list does the expensive filtering for free. `.optionOnScreenOnly` is the
    /// current-Space membership test, so it excludes other Spaces and minimised windows in one
    /// predicate — which matters more than it sounds: `getAllWindowElements` asks each app for
    /// *all* its windows, so without this the multi-window actions move windows on Spaces the user
    /// is not looking at, and the damage is invisible until they switch. The list also carries the
    /// level, owner name and frame needed to drop the Dock, desktop widgets and Notification
    /// Center, and to pick the screen, without a single accessibility round trip. Only survivors
    /// cost AX reads, and those are one window-list enumeration per app rather than per window.
    private static func visibleCandidates(on screen: NSScreen, screensOrdered: [NSScreen]) -> [Candidate] {
        let screenDetection = ScreenDetection()
        let infos = WindowUtil.getWindowList().filter { info in
            info.level == 0
                && !excludedProcessNames.contains(info.processName ?? "")
                && info.frame.width >= 1 && info.frame.height >= 1
                && screenDetection.screenContaining(info.frame, screens: screensOrdered) == screen
        }

        /// Walked in the order the list arrives in, which is front to back, because that order is
        /// the whole basis of "the last selected window". Each application is still asked for its
        /// window list only once.
        var elementsByPid = [pid_t: [CGWindowID: AccessibilityElement]]()
        var candidates = [Candidate]()
        for info in infos {
            if elementsByPid[info.pid] == nil {
                var byId = [CGWindowID: AccessibilityElement]()
                for element in AccessibilityElement(info.pid).windowElements ?? [] {
                    if let id = element.windowId { byId[id] = element }
                }
                elementsByPid[info.pid] = byId
            }
            guard let element = elementsByPid[info.pid]?[info.id] else { continue }
            candidates.append(Candidate(element: element, id: info.id, frame: info.frame))
        }
        return candidates
    }

    private static func refuse(_ reason: String) {
        NSSound.beep()
        Logger.log("fill: \(reason)")
    }

    /// Keeps the focused window exactly where it is and expands the window you were using before
    /// it to fill the space it leaves.
    ///
    /// "The last selected window" is the second window in the CoreGraphics on-screen list, which
    /// arrives front to back. That is free, needs no focus tracking of its own, and matches what
    /// the user can see: the window behind the one they are in.
    ///
    /// Not animated, for the reasons on `execute`, and it never calls `bringToFront`: that
    /// activates the owning application, which would take focus off the window the user just
    /// placed.
    ///
    /// Undo is the existing `restore` action. The restore rect is recorded before the move, so
    /// focusing the filled window and pressing restore puts it back — the same granularity as
    /// every other undo in the app.
    static func fillRestWithLastSelectedWindow(windowElement: AccessibilityElement? = nil) {
        let start = CACurrentMediaTime()

        guard let anchor = windowElement ?? AccessibilityElement.getFrontWindowElement() else {
            refuse("no focused window to fill around")
            return
        }
        guard anchor.isSheet != true, anchor.isSystemDialog != true else {
            refuse("the focused window is a sheet or a system dialog")
            return
        }
        guard let anchorId = anchor.getWindowId() else {
            refuse("cannot resolve the focused window's id")
            return
        }
        guard let screens = ScreenDetection().detectScreens(using: anchor) else {
            refuse("cannot detect the screen of the focused window")
            return
        }

        /// Where the anchor is *going* if its own move is still animating, so a shortcut pressed
        /// mid-animation does not measure a halfway frame. And where Rectangle last put it, if it
        /// is still sitting there: a half placed by an action then leaves an exactly complementary
        /// band rather than one a point off from the app's own rounding.
        var anchorFrame = AnimatedWindowMover.shared.targetFrame(for: anchor) ?? anchor.frame
        if let recorded = AppDelegate.windowHistory.lastRectangleActions[anchorId]?.rect,
           approximatelyEqual(recorded, anchorFrame) {
            anchorFrame = recorded
        }
        guard !anchorFrame.isNull else {
            refuse("cannot read the focused window's frame")
            return
        }

        let visibleFrame = screens.currentScreen.adjustedVisibleFrame().screenFlipped
        let minSize = minimumWindowSize(in: visibleFrame)

        guard let target = visibleCandidates(on: screens.currentScreen, screensOrdered: screens.screensOrdered)
            .first(where: { candidate in
                guard candidate.id != anchorId,
                      candidate.element.isWindow == true,
                      candidate.element.isSheet != true,
                      candidate.element.isStandardWindow == true,
                      candidate.element.isResizable() else { return false }
                /// A window shelved in the Stage Manager strip is shelved deliberately, and
                /// `SnappingManager.canSnap` already refuses to move one for the same reason.
                guard StageUtil.stageCapable, StageUtil.stageEnabled else { return true }
                return StageUtil.getStageStripWindowGroup(candidate.id, screens.currentScreen) == nil
            })
        else {
            refuse("no other window on this screen to fill with")
            return
        }

        guard let rect = fillRect(anchor: anchorFrame, visibleFrame: visibleFrame,
                                  gapSize: CGFloat(Defaults.gapSize.value), minSize: minSize) else {
            refuse("the focused window leaves nothing bigger than \(Int(minSize.width))x\(Int(minSize.height))")
            return
        }

        /// Ask the WindowServer whether the window would actually take the rect before writing it.
        /// Upstream corrects a refused size after the fact with a second pass; predicting it costs
        /// one query and never shows the correction. An unknown answer counts as a refusal: a
        /// freshly opened window reports nothing for the first seconds of its life, and filling
        /// the screen with a window that then clamps is worse than not filling it.
        guard let achievable = target.element.achievableSize(for: rect.size),
              abs(achievable.width - rect.width) <= 1, abs(achievable.height - rect.height) <= 1 else {
            refuse("the last selected window will not take \(Int(rect.width))x\(Int(rect.height))")
            return
        }

        guard !approximatelyEqual(target.frame, rect) else {
            Logger.log("fill: the last selected window already fills the space")
            return
        }

        /// Same rule `WindowManager` uses: only claim the restore rect if the window has not
        /// already got one from a position the user chose, so a repeat press does not overwrite the
        /// original with an already-filled frame.
        let history = AppDelegate.windowHistory
        if history.restoreRects[target.id] == nil
            || history.lastRectangleActions[target.id]?.rect != target.frame {
            history.restoreRects[target.id] = target.frame
        }

        let hadEnhancedUI = target.element.disableEnhancedUserInterfaceForAnimation()
        AnimatedWindowMover.shared.cancel(target.element)
        target.element.setFrame(rect)
        if hadEnhancedUI { target.element.restoreEnhancedUserInterfaceAfterAnimation() }

        history.lastRectangleActions[target.id] = RectangleAction(
            action: .fillRest, subAction: nil, rect: rect, count: 1)

        Logger.log(String(format: "fill: last selected window filled %.0fx%.0f in %.0f ms",
                          rect.width, rect.height, (CACurrentMediaTime() - start) * 1000))
    }

    private static func approximatelyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1
            && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }
}
