/// WindowManager.swift

import Cocoa

class WindowManager {

    private let screenDetection: ScreenDetection
    private let standardWindowMoverChain: [WindowMover]
    private let fixedSizeWindowMoverChain: [WindowMover]
    
    init(screenDetection: ScreenDetection = ScreenDetection()) {
        self.screenDetection = screenDetection
        standardWindowMoverChain = [
            StandardWindowMover(),
            EdgeAlignmentWindowMover(),
            BestEffortWindowMover()
        ]

        fixedSizeWindowMoverChain = [
            FixedSizeWindowMover(),
            BestEffortWindowMover()
        ]
    }
    
    func recordAction(windowId: CGWindowID?,
                      resultingRect: CGRect,
                      action: WindowAction,
                      subAction: SubWindowAction?,
                      incrementCount: Bool = true) {
        guard let windowId else { return }
        let newCount: Int
        if let lastRectangleAction = AppDelegate.windowHistory.lastRectangleActions[windowId],
           lastRectangleAction.action == action {
            newCount = incrementCount ? lastRectangleAction.count + 1 : lastRectangleAction.count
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
        guard let frontmostWindowElement = parameters.windowElement ?? AccessibilityElement.getFrontWindowElement()
        else {
            NSSound.beep()
            return
        }
        
        // The window id can be unavailable when macOS stops vending window info
        // after a session transition (#640). Actions still execute; only
        // window-id-keyed history is skipped.
        let windowId = parameters.windowId ?? frontmostWindowElement.getWindowId()

        let action = parameters.action
        
        if action == .restore {
            guard let windowId else {
                NSSound.beep()
                return
            }
            if let restoreRect = AppDelegate.windowHistory.restoreRects[windowId] {
                frontmostWindowElement.setFrame(restoreRect)
            }
            AppDelegate.windowHistory.lastRectangleActions.removeValue(forKey: windowId)
            return
        }
        
        // An explicit screen (display cycling) or the cursor screen controls the
        // calculation, but neither necessarily contains the window before it moves.
        let sourceScreens = screenDetection.detectScreens(using: frontmostWindowElement)
        var screens: UsableScreens?
        if let screen = parameters.screen {
            screens = UsableScreens(currentScreen: screen, numScreens: 1)
        } else {
            screens = Defaults.useCursorScreenDetection.enabled
            ? screenDetection.detectScreensAtCursor()
            : sourceScreens
        }
        
        guard let usableScreens = screens, let sourceScreens else {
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
        
        var lastRectangleAction = windowId.flatMap { AppDelegate.windowHistory.lastRectangleActions[$0] }
        
        let windowMovedExternally = currentWindowRect != lastRectangleAction?.rect
        
        if windowMovedExternally {
            lastRectangleAction = nil
            if let windowId {
                AppDelegate.windowHistory.lastRectangleActions.removeValue(forKey: windowId)
            }
        }
        
        if parameters.updateRestoreRect, let windowId {
            if AppDelegate.windowHistory.restoreRects[windowId] == nil
                || windowMovedExternally {
                AppDelegate.windowHistory.restoreRects[windowId] = currentWindowRect
            }
        }
        
        let ignoreTodo = windowId.map { TodoManager.isTodoWindow($0) } ?? false
        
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
            
            calcResult.rect = GapCalculation.applyGaps(calcResult.rect, dimension: gapsApplicable, sharedEdges: gapSharedEdges, gapSize: Defaults.gapSize.value, skipTopGap: Defaults.skipGapTopEdge.enabled)
        }

        if Defaults.cyclingOverlapOffset.userEnabled, action.overlapOffsetApplies {
            calcResult.rect = OverlapOffsetGeometry.applyOverlapOffsetIfNeeded(calcResult.rect, windowId: windowId, screen: calcResult.screen)
        }

        let isFixedSize = (!frontmostWindowElement.isResizable() && action.resizes) || frontmostWindowElement.isSystemDialog == true
        let visibleFrameOfDestinationScreen = calcResult.resultingScreenFrame ?? calcResult.screen.adjustedVisibleFrame(ignoreTodo)
        let isMovedAcrossDisplays = sourceScreens.currentScreen != calcResult.screen
        let cooperativeCornerPlan = cooperativeCornerResizePlan(focusedWindowId: windowId,
                                                                focusedWindowIsFixedSize: isFixedSize,
                                                                focusedWindowMinimumSize: frontmostWindowElement.minimumSize,
                                                                action: action,
                                                                source: parameters.source,
                                                                oldFocusedFrame: currentNormalizedRect,
                                                                newFocusedFrame: calcResult.rect,
                                                                screenFrame: visibleFrameOfDestinationScreen,
                                                                destinationScreenIsCurrentScreen: !isMovedAcrossDisplays,
                                                                lastRectangleAction: lastRectangleAction)
        if let cooperativeCornerPlan {
            calcResult.rect = cooperativeCornerPlan.focusedFrame
            if let sideSplitRecordingFrame = cooperativeCornerPlan.sideSplitRecordingFrame {
                calcResult.initialRect = sideSplitRecordingFrame
            }
        }

        if cooperativeCornerPlan == nil {
            ActiveSideSplitRatios.shared.recordSideAction(calcResult.resultingAction,
                                                          targetFrame: calcResult.initialRect,
                                                          screenFrame: visibleFrameOfDestinationScreen)
        }

        if let cooperativeCornerPlan {
            if !cooperativeCornerPlan.needsApplication(focusedCurrentFrame: currentNormalizedRect) {
                ActiveSideSplitRatios.shared.recordAchievedCooperativeAction(cooperativeCornerPlan.action,
                                                                            achievedFrame: currentNormalizedRect,
                                                                            screenFrame: cooperativeCornerPlan.screenFrame,
                                                                            gapSize: cooperativeCornerPlan.gapSize)
                Logger.log("Cooperative resize no-op: solved frames already match current frames")
                recordAction(windowId: windowId, resultingRect: currentWindowRect, action: calcResult.resultingAction, subAction: calcResult.resultingSubAction)
                return
            }
        } else if currentNormalizedRect.equalTo(calcResult.rect) {
            Logger.log("Current frame is equal to new frame")

            recordAction(windowId: windowId, resultingRect: currentWindowRect, action: calcResult.resultingAction, subAction: calcResult.resultingSubAction)

            return
        }

        let proposedRect = calcResult.rect.screenFlipped
        let achievableSize = frontmostWindowElement.achievableSize(for: proposedRect.size)
        /// The same alignment the movers will apply, so the animation aims where the window
        /// actually lands. `initialRect` is the pre-gap rect, so it touches the screen edge
        /// exactly when the action points at that edge.
        let alignmentEdges = Defaults.moveFixedSizeToEdge.value.alignmentEdges(
            for: calcResult.initialRect.screenFlipped,
            in: visibleFrameOfDestinationScreen.screenFlipped
        )
        let destination = Self.destination(proposedRect: proposedRect,
                                           currentRect: currentWindowRect,
                                           isFixedSize: isFixedSize,
                                           achievableSize: achievableSize,
                                           visibleFrameOfScreen: visibleFrameOfDestinationScreen,
                                           sharedEdges: alignmentEdges,
                                           action: action)

        let resultParameters = ResultParameters(windowId: windowId,
                                                action: action,
                                                windowElement: frontmostWindowElement,
                                                calcResult: calcResult,
                                                usableScreens: sourceScreens,
                                                visibleFrameOfScreen: visibleFrameOfDestinationScreen,
                                                source: parameters.source,
                                                isFixedSize: isFixedSize,
                                                destination: destination)

        /// Already done. A window that cannot take the requested size and is already sitting where
        /// that size belongs has nowhere to go, and cycling an action through 1/2, 2/3 and 1/3
        /// would otherwise jitter it in place on every press.
        ///
        /// Both halves of the test matter. Skipping merely because the size does not match would
        /// break a resizable window that happens to be in the right spot at the wrong size — the
        /// shortcut would appear dead. So the size has to be genuinely unreachable, not just
        /// currently wrong.
        if cooperativeCornerPlan == nil,
           achievableSize == currentWindowRect.size,
           destination.equalTo(currentWindowRect) {
            Logger.log("Window is already at its destination and cannot resize further")
            recordAction(windowId: windowId, resultingRect: currentWindowRect, action: calcResult.resultingAction, subAction: calcResult.resultingSubAction)
            return
        }

        /// Runs the mover chain and every post-move step that depends on where the window
        /// actually landed — action history, cursor warp, the clamped cross-display retry and the
        /// cooperative-resize cleanup. All of it needs the window to have finished moving, so the
        /// animation runs ahead of it rather than as a mover in the chain.
        let applyAndFinish = { [weak self] in
            guard let self else { return }

            var resultingRect: CGRect
            if let cooperativeCornerPlan {
                resultingRect = self.applyCooperativeCornerResize(result: resultParameters,
                                                                  plan: cooperativeCornerPlan)
            } else {
                resultingRect = self.apply(result: resultParameters)
            }

            if let cooperativeCornerPlan {
                // AX can enforce a minimum size that was not reported before the settling pass.
                ActiveSideSplitRatios.shared.recordAchievedCooperativeAction(cooperativeCornerPlan.action,
                                                                            achievedFrame: resultingRect.screenFlipped,
                                                                            screenFrame: cooperativeCornerPlan.screenFrame,
                                                                            gapSize: cooperativeCornerPlan.gapSize)
            }

            if isMovedAcrossDisplays {
                if calcResult.rect.size != resultingRect.size {
                    Logger.log("Window size wasn't applied perfectly across displays. Trying again.")
                    resultingRect = self.apply(result: resultParameters)

                    if calcResult.rect.size != resultingRect.size {
                        Logger.log("Final attempt to adjust across displays.")
                        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) { [weak self] in
                            guard let self else { return }
                            let finalRect = self.apply(result: resultParameters)
                            self.windowMovedAcrossDisplays(windowElement: frontmostWindowElement, resultingRect: finalRect)
                            self.postProcess(result: resultParameters, resultingRect: finalRect)
                        }
                        return
                    }
                }
                self.windowMovedAcrossDisplays(windowElement: frontmostWindowElement, resultingRect: resultingRect)
            }

            if !isMovedAcrossDisplays {
                self.applyCooperativeCornerCleanupIfNeeded(focusedWindowId: windowId,
                                                           source: parameters.source,
                                                           oldFocusedFrame: currentNormalizedRect,
                                                           newFocusedFrame: resultingRect.screenFlipped,
                                                           screenFrame: sourceScreens.currentScreen.adjustedVisibleFrame(ignoreTodo),
                                                           currentAction: action,
                                                           lastRectangleAction: lastRectangleAction)
                resultingRect = frontmostWindowElement.frame
            }

            self.postProcess(result: resultParameters, resultingRect: resultingRect)
        }

        /// Animate first, then apply. A cooperative corner resize moves a second window in step
        /// with this one, so it is applied directly rather than animated.
        if cooperativeCornerPlan == nil, !Defaults.windowAnimation.userDisabled {
            AnimatedWindowMover.shared.animate(frontmostWindowElement,
                                               to: destination,
                                               duration: TimeInterval(Defaults.windowAnimationDuration.value)) {
                applyAndFinish()
            }
            return
        }

        applyAndFinish()
    }

    /// Where the window will actually come to rest.
    ///
    /// Used both to aim the animation and to drive the mover chain. Handing the chain the
    /// proposed rect instead means `StandardWindowMover` writes an origin computed for a size the
    /// window may not accept, and `BestEffortWindowMover` corrects it a moment later — two writes
    /// with a screen refresh between them, so the window visibly flicks through the wrong
    /// position for a frame on arrival.
    ///
    /// For a resizable window that is the proposed rect. A window that cannot fill the proposed
    /// rect keeps its own size and is aligned inside it by `ClampedWindowAligner`, so animating
    /// towards the proposed rect would travel to the wrong place and snap on the final move.
    /// Non-resizable windows are worth animating precisely because only their origin changes —
    /// the cheap case for the animator.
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
    ///   - sharedEdges: the screen edges the un-gapped proposed rect sits against, filtered by
    ///     `Defaults.moveFixedSizeToEdge` — exactly what `FixedSizeWindowMover` and
    ///     `EdgeAlignmentWindowMover` hand to `ClampedWindowAligner`.
    static func destination(proposedRect: CGRect,
                            currentRect: CGRect,
                            isFixedSize: Bool,
                            achievableSize: CGSize?,
                            visibleFrameOfScreen: CGRect,
                            sharedEdges: Edge,
                            action: WindowAction?) -> CGRect {
        guard !currentRect.isNull else { return proposedRect }

        /// A resizable window starts from the proposed rect, which is what `StandardWindowMover`
        /// would write on its own; only a fixed-size window starts from its own frame, as
        /// `FixedSizeWindowMover` does. Starting both from the current frame and relying on the
        /// `achievableSize` substitution below to correct the size is the bug this replaced: the
        /// WindowServer has no constraint record for a window it has only just seen, a freshly
        /// opened window reports zeroes for the first seconds of its life, and the destination
        /// then carried the size the window already had — so every action moved it without ever
        /// resizing it until something made the app publish its constraints.
        ///
        /// The origin matters as much as the size here. `ClampedWindowAligner` only touches an
        /// axis whose length differs from the zone's, since it exists to correct a window that
        /// clamped smaller than its zone *after* the standard mover already placed it. Handing it
        /// a rect that fits the zone exactly leaves the origin untouched, so the origin has to
        /// come in already correct rather than be derived from it.
        var sizedRect = isFixedSize ? currentRect : proposedRect

        /// Substitute the achievable length only on an axis the action actually asked to change.
        /// maximizeHeight proposes the window's own x and width, so there is no horizontal
        /// placement to decide — and a width the WindowServer clamps below the current one would
        /// make the area wider than the window, sending the aligner down an edge-hugging branch
        /// and sliding the window sideways on a vertical-only action.
        if let achievableSize {
            if proposedRect.width != currentRect.width { sizedRect.size.width = achievableSize.width }
            if proposedRect.height != currentRect.height { sizedRect.size.height = achievableSize.height }
        }

        /// Placed and clamped exactly as the movers will place and clamp it after the move, so the
        /// animation travels to the window's real destination instead of being corrected on
        /// arrival.
        let placedRect = ClampedWindowAligner.aligned(window: sizedRect,
                                                      inZone: proposedRect,
                                                      sharedEdges: sharedEdges)
        return BestEffortWindowMover.clamped(placedRect, to: visibleFrameOfScreen, action: action)
    }

    /// Move/resize a window based on the calculation results.
    /// - Returns: The rect of the window after applying the window action
    func apply(result: ResultParameters) -> CGRect {
        /// The real destination, not the proposed rect: see `destination(proposedRect:...)`.
        /// Writing the proposed origin and letting BestEffortWindowMover correct it costs a
        /// visible frame.
        let newRect = result.destination.screenFlipped
        if !result.windowElement.frame.screenFlipped.equalTo(newRect) {
            moveWindow(toRect: newRect, result: result)
        }
        return result.windowElement.frame
    }

    func moveWindow(toRect rect: CGRect, result: ResultParameters) {
        let windowMoverChain = result.isFixedSize
        ? fixedSizeWindowMoverChain
        : standardWindowMoverChain
        for windowMover in windowMoverChain {
            windowMover.moveWindow(toRect: rect, resultParameters: result)
        }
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
}

struct ResultParameters {
    let windowId: CGWindowID?
    let action: WindowAction
    let windowElement: AccessibilityElement
    let calcResult: WindowCalculationResult
    let usableScreens: UsableScreens
    let visibleFrameOfScreen: CGRect
    let source: ExecutionSource
    let isFixedSize: Bool
    /// Where the window comes to rest — see `WindowManager.destination(proposedRect:...)`.
    /// Resolved before anything moves, because it is derived from the window's pre-move frame.
    let destination: CGRect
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
