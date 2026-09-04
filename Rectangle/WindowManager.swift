//
//  WindowManager.swift
//  Rectangle, Ported from Spectacle
//
//  Created by Ryan Hanson on 6/12/19.
//  Copyright © 2019 Ryan Hanson. All rights reserved.
//

import Cocoa

class WindowManager {
    
    private let screenDetection = ScreenDetection()
    private let standardWindowMoverChain: [WindowMover]
    private let fixedSizeWindowMoverChain: [WindowMover]

    init() {
        standardWindowMoverChain = [
            StandardWindowMover(),
            BestEffortWindowMover()
        ]

        fixedSizeWindowMoverChain = [
            CenteringFixedSizedWindowMover(),
            BestEffortWindowMover()
        ]
    }
    
    private func recordAction(windowId: CGWindowID, resultingRect: CGRect, action: WindowAction, subAction: SubWindowAction?) {
        let newCount: Int
        if let lastRectangleAction = AppDelegate.windowHistory.lastRectangleActions[windowId], lastRectangleAction.action == action {
            newCount = lastRectangleAction.count + 1
        } else {
            newCount = 1
        }
        
        AppDelegate.windowHistory.lastRectangleActions[windowId] = RectangleAction(
            action: action,
            subAction: subAction,
            rect: resultingRect,
            count: newCount
        )
    }
    
    func execute(_ parameters: ExecutionParameters) {
        guard let frontmostWindowElement = parameters.windowElement ?? AccessibilityElement.getFrontWindowElement(),
              let windowId = parameters.windowId ?? frontmostWindowElement.getWindowId()
        else {
            NSSound.beep()
            return
        }
        
        let action = parameters.action
        
        if action == .restore {
            if let restoreRect = AppDelegate.windowHistory.restoreRects[windowId] {
                frontmostWindowElement.setFrame(restoreRect)
            }
            AppDelegate.windowHistory.lastRectangleActions.removeValue(forKey: windowId)
            return
        }
        
        var screens: UsableScreens?
        if let screen = parameters.screen {
            screens = UsableScreens(currentScreen: screen, numScreens: 1)
        } else {
            screens = Defaults.useCursorScreenDetection.enabled
            ? screenDetection.detectScreensAtCursor()
            : screenDetection.detectScreens(using: frontmostWindowElement)
        }
        
        guard let usableScreens = screens else {
            NSSound.beep()
            Logger.log("Unable to obtain usable screens")
            return
        }
        
        /// Where the window is *going*, if it is still animating there — see
        /// `AnimatedWindowMover.targetFrame(for:)`. A shortcut pressed mid-animation would
        /// otherwise be answered from a transient frame, which reads as the window having been
        /// moved externally: the action history that drives cycling is dropped, the restore rect
        /// is overwritten with a halfway frame, and the calculation runs off a rect that was never
        /// a resting place.
        let currentWindowRect = AnimatedWindowMover.shared.targetFrame(for: frontmostWindowElement)
            ?? frontmostWindowElement.frame
        
        var lastRectangleAction = AppDelegate.windowHistory.lastRectangleActions[windowId]
        
        let windowMovedExternally = currentWindowRect != lastRectangleAction?.rect
        
        if windowMovedExternally {
            lastRectangleAction = nil
            AppDelegate.windowHistory.lastRectangleActions.removeValue(forKey: windowId)
        }
        
        if parameters.updateRestoreRect {
            if AppDelegate.windowHistory.restoreRects[windowId] == nil
                || windowMovedExternally {
                AppDelegate.windowHistory.restoreRects[windowId] = currentWindowRect
            }
        }
        
        let ignoreTodo = TodoManager.isTodoWindow(windowId)
        
        if frontmostWindowElement.isSheet == true
            || currentWindowRect.isNull
            || usableScreens.frameOfCurrentScreen.isNull
            || usableScreens.currentScreen.adjustedVisibleFrame(ignoreTodo).isNull {
            NSSound.beep()
            Logger.log("Window is not snappable or usable screen is not valid")
            return
        }
        
        let currentNormalizedRect = currentWindowRect.screenFlipped
        let currentWindow = Window(id: windowId, rect: currentNormalizedRect)
        
        let windowCalculation = WindowCalculationFactory.calculationsByAction[action]
        
        let calculationParams = WindowCalculationParameters(window: currentWindow, usableScreens: usableScreens, action: action, lastAction: lastRectangleAction, ignoreTodo: ignoreTodo)
        guard var calcResult = windowCalculation?.calculate(calculationParams) else {
            NSSound.beep()
            Logger.log("Nil calculation result")
            return
        }
        
        let gapsApplicable = calcResult.resultingAction.gapsApplicable
        
        if Defaults.gapSize.value > 0, gapsApplicable != .none {
            let gapSharedEdges = calcResult.resultingSubAction?.gapSharedEdge ?? calcResult.resultingAction.gapSharedEdge
            
            calcResult.rect = GapCalculation.applyGaps(calcResult.rect, dimension: gapsApplicable, sharedEdges: gapSharedEdges, gapSize: Defaults.gapSize.value)
        }

        if currentNormalizedRect.equalTo(calcResult.rect) {
            Logger.log("Current frame is equal to new frame")
            
            recordAction(windowId: windowId, resultingRect: currentWindowRect, action: calcResult.resultingAction, subAction: calcResult.resultingSubAction)
            
            return
        }
        
        let visibleFrameOfDestinationScreen = calcResult.resultingScreenFrame ?? calcResult.screen.adjustedVisibleFrame(ignoreTodo)
        let isFixedSize = (!frontmostWindowElement.isResizable() && action.resizes) || frontmostWindowElement.isSystemDialog == true
        let proposedRect = calcResult.rect.screenFlipped
        let achievableSize = frontmostWindowElement.achievableSize(for: proposedRect.size)
        let destination = Self.destination(proposedRect: proposedRect,
                                           currentRect: currentWindowRect,
                                           isFixedSize: isFixedSize,
                                           achievableSize: achievableSize,
                                           visibleFrameOfScreen: visibleFrameOfDestinationScreen,
                                           action: action)
        let resultParameters = ResultParameters(windowId: windowId,
                                                action: action,
                                                windowElement: frontmostWindowElement,
                                                calcResult: calcResult,
                                                usableScreens: usableScreens,
                                                visibleFrameOfScreen: visibleFrameOfDestinationScreen,
                                                source: parameters.source,
                                                isFixedSize: isFixedSize,
                                                destination: destination)

        let isMovedAcrossDisplays = usableScreens.currentScreen != calcResult.screen

        /// Already done. A window that cannot take the requested size and is already sitting where
        /// that size belongs has nowhere to go, and cycling an action through 1/2, 2/3 and 1/3
        /// would otherwise jitter it in place on every press.
        ///
        /// Both halves of the test matter. Skipping merely because the size does not match would
        /// break a resizable window that happens to be in the right spot at the wrong size — the
        /// shortcut would appear dead. So the size has to be genuinely unreachable, not just
        /// currently wrong.
        if achievableSize == currentWindowRect.size, destination.equalTo(currentWindowRect) {
            Logger.log("Window is already at its destination and cannot resize further")
            recordAction(windowId: windowId, resultingRect: currentWindowRect, action: calcResult.resultingAction, subAction: calcResult.resultingSubAction)
            return
        }

        /// Animate first, then apply. `applyAndFinish` samples the live window frame to record
        /// history, warp the cursor, and check for a clamped cross-display resize — all of which
        /// need the window to have finished moving, so the animation runs ahead of it rather
        /// than as a mover in the chain.
        if !Defaults.windowAnimation.userDisabled {
            AnimatedWindowMover.shared.animate(frontmostWindowElement,
                                               to: destination,
                                               duration: TimeInterval(Defaults.windowAnimationDuration.value)) { [weak self] in
                self?.applyAndFinish(result: resultParameters, isMovedAcrossDisplays: isMovedAcrossDisplays)
            }
            return
        }

        applyAndFinish(result: resultParameters, isMovedAcrossDisplays: isMovedAcrossDisplays)
    }

    /// Where the window will actually come to rest.
    ///
    /// Used both to aim the animation and to drive the mover chain. Handing the chain the
    /// proposed rect instead means `StandardWindowMover` writes an origin computed for a size the
    /// window may not accept, and `BestEffortWindowMover` corrects it a moment later — two writes
    /// with a screen refresh between them, so the window visibly flicks through the wrong
    /// position for a frame on arrival.
    ///
    /// For a resizable window that is the proposed rect. A fixed-size window keeps its own size
    /// and gets centered inside the proposed rect instead, so animating towards the proposed rect
    /// would travel to the wrong place and snap on the final move. Non-resizable windows are worth
    /// animating precisely because only their origin changes — the cheap case for the animator.
    ///
    /// Pure, and resolved once per action into `ResultParameters.destination`. It is derived from
    /// the window's frame *before* the move, so it cannot be recomputed later: by the time the
    /// chain runs, the animation has already moved the window, and re-deriving it there would aim
    /// at somewhere the animation never travelled. The inputs also cost an AX frame read, a
    /// window-id lookup and a WindowServer constraint query, none of which change mid-action.
    ///
    /// - Parameters:
    ///   - currentRect: the window's frame before anything moves.
    ///   - isFixedSize: whether the window keeps its own size, i.e. which mover chain will run.
    ///   - achievableSize: the size the WindowServer says the window will actually take, or nil
    ///     when it could not be queried. A window pinned on one axis — Settings is fixed-width but
    ///     resizable vertically — keeps that dimension, and aiming at the proposed rect would send
    ///     the animation somewhere it never arrives. A window that resizes freely reports the
    ///     proposed size straight back, so this resolves to the proposed rect for the common case.
    static func destination(proposedRect: CGRect,
                            currentRect: CGRect,
                            isFixedSize: Bool,
                            achievableSize: CGSize?,
                            visibleFrameOfScreen: CGRect,
                            action: WindowAction?) -> CGRect {
        guard !currentRect.isNull else { return proposedRect }

        var sizedRect = currentRect

        /// Unknown constraints must fall back to the size the action asked for, which is what the
        /// movers would write on their own. The WindowServer has no constraint record for a window
        /// it has only just seen — a freshly opened window reports zeroes for the first seconds of
        /// its life — so falling back to the window's *current* size instead writes the size it
        /// already has, and every action moves the window without resizing it until something else
        /// makes the app publish its constraints.
        if !isFixedSize {
            sizedRect.size = proposedRect.size
        }

        /// Substitute the achievable length only on an axis the action actually asked to change.
        /// maximizeHeight proposes the window's own x and width, so there is no horizontal
        /// placement to decide — and a width the WindowServer clamps below the current one would
        /// make the area wider than the window, sending `aligned` down an edge-hugging branch and
        /// sliding the window sideways on a vertical-only action.
        if let achievableSize {
            if proposedRect.width != currentRect.width { sizedRect.size.width = achievableSize.width }
            if proposedRect.height != currentRect.height { sizedRect.size.height = achievableSize.height }
        }

        /// Placed and clamped exactly as the movers will place and clamp it after the move, so the
        /// animation travels to the window's real destination instead of being corrected on
        /// arrival.
        let placedRect = CenteringFixedSizedWindowMover.aligned(sizedRect, in: proposedRect,
                                                               visibleFrameOfScreen: visibleFrameOfScreen)
        return BestEffortWindowMover.clamped(placedRect, to: visibleFrameOfScreen, action: action)
    }

    /// Runs the mover chain and every post-move step that depends on where the window actually
    /// landed. Split out of `execute` so the animated path can defer all of it until the
    /// animation has finished.
    private func applyAndFinish(result: ResultParameters, isMovedAcrossDisplays: Bool) {
        var resultingRect = apply(result: result)

        if isMovedAcrossDisplays {
            if result.calcResult.rect.height != resultingRect.height {
                Logger.log("Window size wasn't applied perfectly across displays. Trying again.")
                resultingRect = apply(result: result)

                if result.calcResult.rect.height != resultingRect.height {
                    Logger.log("Final attempt to adjust across displays.")
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) { [weak self] in
                        guard let self else { return }
                        let finalRect = self.apply(result: result)
                        self.windowMovedAcrossDisplays(windowElement: result.windowElement, resultingRect: finalRect)
                        self.postProcess(result: result, resultingRect: finalRect)
                    }
                    return
                }
            }
            windowMovedAcrossDisplays(windowElement: result.windowElement, resultingRect: resultingRect)
        }

        postProcess(result: result, resultingRect: resultingRect)
    }
    
    /// Move/resize a window based on the calculation results.
    /// - Returns: The rect of the window after applying the window action
    func apply(result: ResultParameters) -> CGRect {
        let windowMoverChain = result.isFixedSize
        ? fixedSizeWindowMoverChain
        : standardWindowMoverChain

        /// The real destination, not the proposed rect: see `destination(proposedRect:...)`.
        /// Writing the proposed origin and letting BestEffortWindowMover correct it costs a
        /// visible frame.
        for windowMover in windowMoverChain {
            windowMover.moveWindowRect(result.destination,
                                       frameOfScreen: result.usableScreens.frameOfCurrentScreen,
                                       visibleFrameOfScreen: result.visibleFrameOfScreen,
                                       frontmostWindowElement: result.windowElement,
                                       action: result.action)
        }
        
        return result.windowElement.frame
    }
    
    func windowMovedAcrossDisplays(windowElement: AccessibilityElement, resultingRect: CGRect) {
        windowElement.bringToFront(force: true)
        
        if Defaults.moveCursorAcrossDisplays.userEnabled {
            CGWarpMouseCursorPosition(resultingRect.centerPoint)
        }
    }
    
    func postProcess(result: ResultParameters, resultingRect: CGRect) {
        let calcResult = result.calcResult
        
        if Defaults.moveCursor.userEnabled, result.source == .keyboardShortcut {
            CGWarpMouseCursorPosition(resultingRect.centerPoint)
        }
        
        recordAction(windowId: result.windowId, resultingRect: resultingRect, action: calcResult.resultingAction, subAction: calcResult.resultingSubAction)
        
        if Logger.logging {
            var logItems = ["\(result.action.name)",
                            "display: \(result.visibleFrameOfScreen.debugDescription)",
                            "calculatedRect: \(result.calcResult.rect.screenFlipped.debugDescription)",
                            "resultRect: \(resultingRect.debugDescription)",
                            "srcScreen: \(result.usableScreens.currentScreen.localizedName)",
                            "destScreen: \(calcResult.screen.localizedName)"]
            if let resultScreens = screenDetection.detectScreens(using: result.windowElement) {
                logItems.append("resultScreen: \(resultScreens.currentScreen.localizedName)")
            }
            Logger.log(logItems.joined(separator: ", "))
        }
    }
    
    struct ResultParameters {
        let windowId: CGWindowID
        let action: WindowAction
        let windowElement: AccessibilityElement
        let calcResult: WindowCalculationResult
        let usableScreens: UsableScreens
        let visibleFrameOfScreen: CGRect
        let source: ExecutionSource
        let isFixedSize: Bool
        /// Where the window comes to rest — see `WindowManager.destination(for:...)`. Resolved
        /// before anything moves, because it is derived from the window's pre-move frame.
        let destination: CGRect
    }
}

struct RectangleAction {
    let action: WindowAction
    let subAction: SubWindowAction?
    let rect: CGRect
    let count: Int
}

struct ExecutionParameters {
    let action: WindowAction
    let updateRestoreRect: Bool
    let screen: NSScreen?
    let windowElement: AccessibilityElement?
    let windowId: CGWindowID?
    let source: ExecutionSource

    init(_ action: WindowAction, updateRestoreRect: Bool = true, screen: NSScreen? = nil, windowElement: AccessibilityElement? = nil, windowId: CGWindowID? = nil, source: ExecutionSource = .keyboardShortcut) {
        self.action = action
        self.updateRestoreRect = updateRestoreRect
        self.screen = screen
        self.windowElement = windowElement
        self.windowId = windowId
        self.source = source
    }
}

enum ExecutionSource {
    case keyboardShortcut, dragToSnap, menuItem, url, titleBar
}
