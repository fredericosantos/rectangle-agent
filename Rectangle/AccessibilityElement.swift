//
//  AccessibilityElement.swift
//  Rectangle, Ported from Spectacle, Combined with snippets from ModMove
//
//  Created by Ryan Hanson on 6/12/19.
//  Copyright © 2019 Ryan Hanson. All rights reserved.
//

import Foundation

/// Reads a window's minimum and maximum size from the WindowServer.
///
/// Private and undocumented, so every entry point degrades to nil rather than assuming success.
/// Signature recovered by disassembling `SLSWindowIteratorGetConstraints`, which copies three
/// 16-byte values out of the iterator: minimum size, maximum size, and current size. A `csel` on
/// a field inside the iterator can shift the output registers by one, so a fourth pointer is
/// passed to keep that branch writing somewhere valid.
private enum SkyLightWindowConstraints {

    private typealias MainConnectionID = @convention(c) () -> Int32
    private typealias QueryWindows = @convention(c) (Int32, CFArray, Int32) -> Unmanaged<AnyObject>?
    private typealias CopyWindows = @convention(c) (AnyObject) -> Unmanaged<AnyObject>?
    private typealias Advance = @convention(c) (AnyObject) -> Bool
    private typealias GetWindowID = @convention(c) (AnyObject) -> UInt32
    private typealias GetConstraints = @convention(c) (AnyObject,
                                                      UnsafeMutablePointer<CGSize>,
                                                      UnsafeMutablePointer<CGSize>,
                                                      UnsafeMutablePointer<CGSize>,
                                                      UnsafeMutablePointer<CGSize>) -> Void

    private struct Entry {
        let connection: Int32
        let queryWindows: QueryWindows
        let copyWindows: CopyWindows
        let advance: Advance
        let windowID: GetWindowID
        let constraints: GetConstraints
    }

    private static let entry: Entry? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let connectionSymbol = dlsym(handle, "SLSMainConnectionID"),
              let querySymbol = dlsym(handle, "SLSWindowQueryWindows"),
              let copySymbol = dlsym(handle, "SLSWindowQueryResultCopyWindows"),
              let advanceSymbol = dlsym(handle, "SLSWindowIteratorAdvance"),
              let windowIDSymbol = dlsym(handle, "SLSWindowIteratorGetWindowID"),
              let constraintsSymbol = dlsym(handle, "SLSWindowIteratorGetConstraints")
        else { return nil }

        return Entry(connection: unsafeBitCast(connectionSymbol, to: MainConnectionID.self)(),
                     queryWindows: unsafeBitCast(querySymbol, to: QueryWindows.self),
                     copyWindows: unsafeBitCast(copySymbol, to: CopyWindows.self),
                     advance: unsafeBitCast(advanceSymbol, to: Advance.self),
                     windowID: unsafeBitCast(windowIDSymbol, to: GetWindowID.self),
                     constraints: unsafeBitCast(constraintsSymbol, to: GetConstraints.self))
    }()

    /// - Returns: the three sizes the routine reports, or nil if it could not be asked. `current`
    ///   is the caller's only check that the output slots are in the order assumed here — see
    ///   `achievableSize(for:)`.
    static func read(_ windowId: CGWindowID) -> (min: CGSize, max: CGSize, current: CGSize)? {
        guard let entry else { return nil }

        let ids = [NSNumber(value: windowId)] as CFArray
        guard let query = entry.queryWindows(entry.connection, ids, 1)?.takeRetainedValue(),
              let iterator = entry.copyWindows(query)?.takeRetainedValue() else { return nil }

        while entry.advance(iterator) {
            guard entry.windowID(iterator) == windowId else { continue }

            var minimum = CGSize.zero, maximum = CGSize.zero, current = CGSize.zero, spare = CGSize.zero
            entry.constraints(iterator, &minimum, &maximum, &current, &spare)

            /// A window reporting no usable bounds tells us nothing; treat it as unknown rather
            /// than clamping everything to zero. Every slot reads zero for the first seconds of a
            /// window's life, before the app has published anything.
            guard maximum.width > 0, maximum.height > 0 else { return nil }

            /// A minimum above the maximum is not a constraint pair, it is evidence the slots do
            /// not mean what we think they mean. Clamping to it would pin the window to the
            /// maximum on both ends.
            guard minimum.width <= maximum.width, minimum.height <= maximum.height else { return nil }

            return (minimum, maximum, current)
        }

        return nil
    }
}

class AccessibilityElement {
    fileprivate let wrappedElement: AXUIElement
    
    init(_ element: AXUIElement) {
        wrappedElement = element
    }
    
    convenience init(_ pid: pid_t) {
        self.init(AXUIElementCreateApplication(pid))
    }
    
    convenience init?(_ bundleIdentifier: String) {
        guard let app = (NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == bundleIdentifier }) else { return nil }
        self.init(app.processIdentifier)
    }
    
    convenience init?(_ position: CGPoint) {
        guard let element = AXUIElement.systemWide.getElementAtPosition(position) else { return nil }
        self.init(element)
    }
    
    private func getElementValue(_ attribute: NSAccessibility.Attribute) -> AccessibilityElement? {
        guard let value = wrappedElement.getValue(attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return AccessibilityElement(value as! AXUIElement)
    }
    
    private func getElementsValue(_ attribute: NSAccessibility.Attribute) -> [AccessibilityElement]? {
        guard let value = wrappedElement.getValue(attribute), let array = value as? [AXUIElement] else { return nil }
        return array.map { AccessibilityElement($0) }
    }
    
    private var role: NSAccessibility.Role? {
        guard let value = wrappedElement.getValue(.role) as? String else { return nil }
        return NSAccessibility.Role(rawValue: value)
    }
    
    private var isApplication: Bool? {
        guard let role = role else { return nil }
        return role == .application
    }
    
    var isWindow: Bool? {
        guard let role = role else { return nil }
        return role == .window
    }
    
    var isSheet: Bool? {
        guard let role = role else { return nil }
        return role == .sheet
    }
    
    var isToolbar: Bool? {
        guard let role = role else { return nil }
        return role == .toolbar
    }
    
    var isGroup: Bool? {
        guard let role = role else { return nil }
        return role == .group
    }
    
    var isTabGroup: Bool? {
        guard let role = role else { return nil }
        return role == .tabGroup
    }
    
    var isStaticText: Bool? {
        guard let role = role else { return nil }
        return role == .staticText
    }
    
    private var subrole: NSAccessibility.Subrole? {
        guard let value = wrappedElement.getValue(.subrole) as? String else { return nil }
        return NSAccessibility.Subrole(rawValue: value)
    }
    
    var isSystemDialog: Bool? {
        guard let subrole = subrole else { return nil }
        return subrole == .systemDialog
    }

    /// Stricter than `isWindow`, which only checks the role. A layout action needs this: Xcode's
    /// Quick Help, and anything else with an `AXFloatingWindow` or `AXDialog` subrole, has the
    /// window role and would otherwise be given a grid cell.
    var isStandardWindow: Bool? {
        guard let subrole = subrole else { return nil }
        return subrole == .standardWindow
    }
    
    private var position: CGPoint? {
        get {
            wrappedElement.getWrappedValue(.position)
        }
        set {
            guard let newValue = newValue else { return }
            wrappedElement.setValue(.position, newValue)
            Logger.log("AX position proposed: \(newValue.debugDescription), result: \(position?.debugDescription ?? "N/A")")
        }
    }
    
    func isResizable() -> Bool {
        if let isResizable = wrappedElement.isValueSettable(.size) {
            return isResizable
        }
        Logger.log("Unable to determine if window is resizeable. Assuming it is.")
        return true
    }
    
    var size: CGSize? {
        get {
            wrappedElement.getWrappedValue(.size)
        }
        set {
            guard let newValue = newValue else { return }
            wrappedElement.setValue(.size, newValue)
            Logger.log("AX sizing proposed: \(newValue.debugDescription), result: \(size?.debugDescription ?? "N/A")")
        }
    }
    
    var frame: CGRect {
        guard let position = position, let size = size else { return .null }
        return .init(origin: position, size: size)
    }
    
    /// The Accessebility API only allows size & position adjustments individually.
    /// To handle moving to different displays, we have to adjust the size then the position, then the size again since macOS will enforce sizes that fit on the current display.
    /// When windows take a long time to adjust size & position, there is some visual stutter with doing each of these actions. The stutter can be slightly reduced by removing the initial size adjustment, which can make unsnap restore appear smoother.
    func setFrame(_ frame: CGRect, adjustSizeFirst: Bool = true) {
        let appElement = applicationElement
        var enhancedUI: Bool? = nil

        if let appElement = appElement {
            enhancedUI = appElement.enhancedUserInterface
            if enhancedUI == true {
                Logger.log("AXEnhancedUserInterface was enabled, will disable before resizing")
                appElement.enhancedUserInterface = false
            }
        }

        if adjustSizeFirst {
            size = frame.size
        }
        position = frame.origin
        size = frame.size

        // If "enhanced user interface" was originally enabled for the app, turn it back on
        if Defaults.enhancedUI.value == .disableEnable, let appElement = appElement, enhancedUI == true {
            appElement.enhancedUserInterface = true
        }
    }

    /// The size this window would actually adopt if asked for `requestedSize`.
    ///
    /// The Accessibility API cannot answer this: `kAXSizeAttribute` is settable or it isn't, there
    /// is no per-axis flag and no minimum or maximum. The WindowServer does know — it is what
    /// Apple's own tiling consults — and unlike window *writes*, which it accepts and silently
    /// ignores for another process's window, constraint *reads* are honoured cross-process.
    ///
    /// Returns nil if the query fails, leaving callers on their previous assumption.
    ///
    /// The routine is private and the `csel` in it can shift which output slot holds what, so the
    /// slot order is assumed, not guaranteed. The third slot is the window's *current* size, which
    /// we already know independently — so it doubles as a checksum on the whole layout. If it does
    /// not match the live frame, the order is not (min, max, current, spare) on this OS and every
    /// other slot is suspect too: fail closed rather than clamp the window to a wrong but
    /// plausible size. Verified on macOS 27, where it matched on 7 of 7 windows.
    func achievableSize(for requestedSize: CGSize) -> CGSize? {
        guard let windowId = getWindowId(),
              let currentSize = size,
              let constraints = SkyLightWindowConstraints.read(windowId),
              abs(constraints.current.width - currentSize.width) <= 1,
              abs(constraints.current.height - currentSize.height) <= 1
        else { return nil }

        return CGSize(width: min(max(requestedSize.width, constraints.min.width), constraints.max.width),
                      height: min(max(requestedSize.height, constraints.min.height), constraints.max.height))
    }

    /// Puts the app into the state `setFrame` writes in, for the whole animation.
    ///
    /// Some apps — Chrome, Electron, anything with `AXEnhancedUserInterface` set — ignore or
    /// fight size writes while it is on, which is the entire reason `setFrame` brackets its own
    /// writes. An animation writes a dozen frames, so every intermediate frame would otherwise be
    /// written in the mode `setFrame` exists to avoid. Bracketing the animation as a whole costs
    /// the same two round trips as one `setFrame`, whereas bracketing each frame would add two per
    /// frame — a read-back per frame is a synchronous IPC we cannot afford.
    ///
    /// - Returns: whether it has to be turned back on afterwards, which honours
    ///   `Defaults.enhancedUI` on exactly the same terms as `setFrame`.
    func disableEnhancedUserInterfaceForAnimation() -> Bool {
        guard enhancedUserInterface == true else { return false }
        Logger.log("AXEnhancedUserInterface was enabled, will disable for the animation")
        enhancedUserInterface = false
        return Defaults.enhancedUI.value == .disableEnable
    }

    func restoreEnhancedUserInterfaceAfterAnimation() {
        enhancedUserInterface = true
    }

    /// Per-frame setters for `AnimatedWindowMover`, one attribute at a time. `setFrame`'s
    /// size/position/size is deliberately not here — the authoritative move at the end of the
    /// animation does it once. The enhanced-UI bracketing is not per-frame either, but it is not
    /// skipped: the animator holds it open across every frame, see above.
    func setAnimationPosition(_ origin: CGPoint) {
        position = origin
    }

    func setAnimationSize(_ newSize: CGSize) {
        size = newSize
    }

    private var childElements: [AccessibilityElement]? {
        getElementsValue(.children)
    }
    
    func getChildElement(_ role: NSAccessibility.Role) -> AccessibilityElement? {
        return childElements?.first { $0.role == role }
    }
    
    func getChildElements(_ role: NSAccessibility.Role) -> [AccessibilityElement]? {
        guard let elements = (childElements?.filter { $0.role == role }), elements.count > 0 else {
            return nil
        }
        return elements
    }
    
    func getChildElement(_ subrole: NSAccessibility.Subrole) -> AccessibilityElement? {
        return childElements?.first { $0.subrole == subrole }
    }
    
    func getChildElements(_ subrole: NSAccessibility.Subrole) -> [AccessibilityElement]? {
        guard let elements = (childElements?.filter { $0.subrole == subrole }), elements.count > 0 else {
            return nil
        }
        return elements
    }
    
    func getSelfOrChildElementRecursively(_ position: CGPoint) -> AccessibilityElement? {
        func getChildElement() -> AccessibilityElement? {
            return element.childElements?
                .map { (element: $0, frame: $0.frame) }
                .filter { $0.frame.contains(position) }
                .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }?
                .element
        }
        var element = self
        var elements = Set<AccessibilityElement>()
        while let childElement = getChildElement(), elements.insert(childElement).inserted {
            element = childElement
        }
        return element
    }
    
    var windowId: CGWindowID? {
        wrappedElement.getWindowId()
    }

    func getWindowId() -> CGWindowID? {
        if let windowId = windowId {
            return windowId
        }
        let frame = frame
        // Take the first match because there's no real way to guarantee which window we're actually getting
        if let pid = pid, let info = (WindowUtil.getWindowList().first { $0.pid == pid && $0.frame == frame }) {
            return info.id
        }
        Logger.log("Unable to obtain window id")
        return nil
    }
    
    var pid: pid_t? {
        wrappedElement.getPid()
    }
    
    var windowElement: AccessibilityElement? {
        if isWindow == true { return self }
        return getElementValue(.window)
    }
    
    private var isMainWindow: Bool? {
        get {
            windowElement?.wrappedElement.getValue(.main) as? Bool
        }
        set {
            guard let newValue = newValue else { return }
            windowElement?.wrappedElement.setValue(.main, newValue)
        }
    }
    
    var isMinimized: Bool? {
        windowElement?.wrappedElement.getValue(.minimized) as? Bool
    }
    
    var isFullScreen: Bool? {
        guard let subrole = windowElement?.getElementValue(.fullScreenButton)?.subrole else { return nil }
        return subrole == .zoomButton
    }
    
    var titleBarFrame: CGRect? {
        guard
            let windowElement,
            case let windowFrame = windowElement.frame,
            windowFrame != .null,
            let closeButtonFrame = windowElement.getChildElement(.closeButton)?.frame,
            closeButtonFrame != .null
        else {
            return nil
        }
        let gap = closeButtonFrame.minY - windowFrame.minY
        let height = 2 * gap + closeButtonFrame.height
        return CGRect(origin: windowFrame.origin, size: CGSize(width: windowFrame.width, height: height))
    }
    
    private var applicationElement: AccessibilityElement? {
        if isApplication == true { return self }
        guard let pid = pid else { return nil }
        return AccessibilityElement(pid)
    }
    
    private var focusedWindowElement: AccessibilityElement? {
        applicationElement?.getElementValue(.focusedWindow)
    }
    
    var windowElements: [AccessibilityElement]? {
        applicationElement?.getElementsValue(.windows)
    }
    
    var isHidden: Bool? {
        applicationElement?.wrappedElement.getValue(.hidden) as? Bool
    }
    
    var enhancedUserInterface: Bool? {
        get {
            applicationElement?.wrappedElement.getValue(.enhancedUserInterface) as? Bool
        }
        set {
            guard let newValue = newValue else { return }
            applicationElement?.wrappedElement.setValue(.enhancedUserInterface, newValue)
        }
    }
    
    // Only for Stage Manager
    var windowIds: [CGWindowID]? {
        wrappedElement.getValue(.windowIds) as? [CGWindowID]
    }
    
    func bringToFront(force: Bool = false) {
        if isMainWindow != true {
            isMainWindow = true
        }
        if let pid = pid, let app = NSRunningApplication(processIdentifier: pid), !app.isActive || force {
            app.activate(options: .activateIgnoringOtherApps)
        }
    }
}

extension AccessibilityElement {
    static func getFrontApplicationElement() -> AccessibilityElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return AccessibilityElement(app.processIdentifier)
    }
    
    static func getFrontWindowElement() -> AccessibilityElement? {
        guard let appElement = getFrontApplicationElement() else {
            Logger.log("Failed to find the application that currently has focus.")
            return nil
        }
        if let focusedWindowElement = appElement.focusedWindowElement {
            return focusedWindowElement
        }
        if let firstWindowElement = appElement.windowElements?.first {
            return firstWindowElement
        }
        Logger.log("Failed to find frontmost window.")
        return nil
    }
    
    private static func getWindowInfo(_ location: CGPoint) -> WindowInfo? {
        WindowUtil.getWindowList().first(where: {windowInfo in
            windowInfo.level < 23 // 23 is the level of the Notification Center
            && !["Dock", "WindowManager"].contains(windowInfo.processName)
            && windowInfo.frame.contains(location)
        })
    }

    static func getWindowElementUnderCursor() -> AccessibilityElement? {
        let position = NSEvent.mouseLocation.screenFlipped
        
        var systemWideFirst = Defaults.systemWideMouseDown.userEnabled
        if Defaults.systemWideMouseDown.notSet, let frontAppId = ApplicationToggle.frontAppId {
            systemWideFirst = Defaults.systemWideMouseDownApps.typedValue?.contains(frontAppId) == true
        }
        
        if systemWideFirst,
            let element = AccessibilityElement(position),
            let windowElement = element.windowElement {
                return windowElement
        }

        if let info = getWindowInfo(position) {
            if !Defaults.dragFromStage.userDisabled {
                if StageUtil.stageCapable && StageUtil.stageEnabled,
                   let group = StageUtil.getStageStripWindowGroup(info.id),
                   let windowId = group.first,
                   windowId != info.id,
                   let element = StageWindowAccessibilityElement(windowId) {
                    return element
                }
            }
            if let windowElements = AccessibilityElement(info.pid).windowElements {
                if let windowElement = (windowElements.first { $0.windowId == info.id }) {
                    return windowElement
                }
                if let windowElement = (windowElements.first { $0.frame == info.frame }) {
                    return windowElement
                }
            }
        }
        
        if !systemWideFirst,
           let element = AccessibilityElement(position),
           let windowElement = element.windowElement {
            
            if Logger.logging, let pid = windowElement.pid {
                let appName = NSRunningApplication(processIdentifier: pid)?.localizedName ?? ""
                Logger.log("Window under cursor fallback matched: \(appName)")
            }
            return windowElement
        }
        Logger.log("Unable to obtain the accessibility element with the specified attribute at mouse location")
        return nil
    }
    
    static func getWindowElement(_ windowId: CGWindowID) -> AccessibilityElement? {
        guard let pid = WindowUtil.getWindowList(ids: [windowId]).first?.pid else { return nil }
        return AccessibilityElement(pid).windowElements?.first { $0.windowId == windowId }
    }
    
    static func getAllWindowElements() -> [AccessibilityElement] {
        return WindowUtil.getWindowList().uniqueMap { $0.pid }.compactMap { AccessibilityElement($0).windowElements }.flatMap { $0 }
    }
}

extension AccessibilityElement: Equatable {
    static func == (lhs: AccessibilityElement, rhs: AccessibilityElement) -> Bool {
        return lhs.wrappedElement == rhs.wrappedElement
    }
}

extension AccessibilityElement: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(wrappedElement)
    }
}

class StageWindowAccessibilityElement: AccessibilityElement {
    private let _windowId: CGWindowID
    
    init?(_ windowId: CGWindowID) {
        guard let element = AccessibilityElement.getWindowElement(windowId) else { return nil }
        _windowId = windowId
        super.init(element.wrappedElement)
    }
    
    override var frame: CGRect {
        let frame = super.frame
        guard !frame.isNull, let windowId = windowId, let info = WindowUtil.getWindowList(ids: [windowId]).first else { return frame }
        return .init(origin: info.frame.origin, size: frame.size)
    }
    
    override var windowId: CGWindowID? {
        _windowId
    }
}

enum EnhancedUI: Int {
    case disableEnable = 1 /// The default behavior - disable Enhanced UI on every window move/resize
    case disableOnly = 2 /// Don't re-enable enhanced UI after it gets disabled
    case frontmostDisable = 3 /// Disable enhanced UI every time the frontmost app gets changed
}
