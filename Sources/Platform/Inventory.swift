import ZenCompatibility
import AppKit
import Policy

// Check physical input as well as session state. Never suppress user events.
func dragInputIsIdle(automatic: Bool = false) -> Bool {
    let keys: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
    let modifiers = CGEventSource.flagsState(.combinedSessionState).intersection(keys)
    func idle(_ events: [CGEventType]) -> TimeInterval {
        events.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType:$0) }.min() ?? 0
    }
    let gestures = idle([.leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                         .scrollWheel, .flagsChanged, .leftMouseDown, .leftMouseUp,
                         .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp])
    return canStartDrag(buttonsDown:NSEvent.pressedMouseButtons != 0,
                        modifiersDown:!modifiers.isEmpty, idle:gestures, automatic:automatic,
                        motionAndTypingIdle:idle([.mouseMoved, .keyDown, .keyUp]))
}

struct Item {
    let id: CGWindowID
    let pid: pid_t
    let app: NSRunningApplication?
    let frame: CGRect
    let visible: Bool
    var extra: SystemExtra?
    var element: AXUIElement?
    var name: String { extra?.name ?? app?.localizedName ?? key ?? "Unknown" }
    var key: String? {
        if let extra { return extra.key }
        guard let app, let bundle = app.bundleIdentifier, !bundle.hasPrefix("com.apple."),
              pid != getpid(), bundle != Bundle.main.bundleIdentifier else { return nil }
        return bundle
    }
    var point: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    static func scan() -> [Item] {
        let rows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        return rows.compactMap { r -> Item? in
            guard r[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.statusWindow)),
                  let id = r[kCGWindowNumber as String] as? CGWindowID,
                  let pid = r[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = r[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.width > 0 else { return nil }
            return Item(id: id, pid: pid, app: NSRunningApplication(processIdentifier: pid),
                        frame: frame, visible: r[kCGWindowIsOnscreen as String] as? Bool ?? false)
        }.sorted { $0.frame.minX < $1.frame.minX }
    }
}

// Status items need the same drag downstream of the session tap and in the owner app,
// including a window number (Quartz field 51) for a button behind the notch.
// Route the down event away from unrelated visible controls.
func drag(_ source: Item, beside target: Item, left: Bool, dividerID: CGWindowID? = nil,
          automatic: Bool = true) async -> Bool {
    let ownDivider = source.id == dividerID && source.pid == getpid() && target.key != nil && target.visible
    guard source.key != nil || ownDivider, source.id != target.id, ZenPermissions.live.isTrusted,
          abs(source.frame.midY - target.frame.midY) < 5, dragInputIsIdle(automatic:automatic) else { return false }
    let end = CGPoint(x: left ? target.frame.minX : target.frame.maxX, y: target.point.y)
    guard let es = CGEventSource(stateID: .privateState) else { return false }
    es.localEventsSuppressionInterval = 0
    func make(_ down: Bool) -> CGEvent? {
        let p = down ? CGPoint(x: 20000,y: 20000) : end
        let e = CGEvent(mouseEventSource: es, mouseType: down ? .leftMouseDown : .leftMouseUp,
                        mouseCursorPosition: p, mouseButton: .left)
        e?.flags = down ? .maskCommand : []
        e?.setIntegerValueField(.eventTargetUnixProcessID,value:Int64(source.pid))
        for field in [CGEventField.mouseEventWindowUnderMousePointer,
                      .mouseEventWindowUnderMousePointerThatCanHandleThisEvent, CGEventField(rawValue:51)!] {
            e?.setIntegerValueField(field,value:Int64(down ? source.id : target.id))
        }
        return e
    }
    guard !Task.isCancelled, let press = make(true), let release = make(false) else { return false }
    for event in [press, release] {
        event.setIntegerValueField(.eventSourceUserData,value:0x425A454E)
    }
    return await DragRelay.send(press:press, release:release, to:source.pid) {
        // Recheck both windows after waiting for the relay and before pressing.
        let current = Item.scan()
        func unchanged(_ item: Item) -> Bool {
            current.contains { $0.id == item.id && $0.pid == item.pid &&
                $0.frame == item.frame && $0.visible == item.visible }
        }
        return unchanged(source) && unchanged(target) && ZenPermissions.live.isTrusted &&
            dragInputIsIdle(automatic:automatic)
    }
}

extension Item {
    // Ignore unplaced windows at the origin (e.g. inactive status items).
    static func bar() -> [Item] {
        var rows = scan().filter { $0.visible || $0.frame.origin != .zero }
        identifyExtras(&rows)
        return rows
    }

    func press(right: Bool) -> Bool {
        guard visible, ZenPermissions.live.isTrusted, !CGEventSource.buttonState(.combinedSessionState, button: .left),
              let fresh = Item.bar().first(where: { $0.id == id && $0.pid == pid && $0.visible }),
              fresh.frame == frame else { return false }
        let button: CGMouseButton = right ? .right : .left
        let types: [CGEventType] = right ? [CGEventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        let events = types.compactMap { type -> CGEvent? in
            guard let e = CGEvent(mouseEventSource: nil, mouseType: type,
                                   mouseCursorPosition: point, mouseButton: button) else { return nil }
            e.flags = []
            e.setIntegerValueField(.eventTargetUnixProcessID, value:Int64(pid))
            e.setIntegerValueField(.mouseEventClickState, value: 1)
            for field in [CGEventField.mouseEventWindowUnderMousePointer,
                          .mouseEventWindowUnderMousePointerThatCanHandleThisEvent, CGEventField(rawValue: 51)!] {
                e.setIntegerValueField(field, value: Int64(id))
            }
            e.setIntegerValueField(.eventSourceUserData,value:0x425A454E)
            return e
        }
        guard events.count == 2, ZenPermissions.live.isTrusted, dragInputIsIdle() else { return false }
        // A menu click only needs the owner. It must never move the pointer
        // or fall through to another app underneath the status item.
        for event in events { event.postToPid(pid) }
        return true
    }

    // Match the exact status item, including apps with several menu extras.
    // A timeout after dispatch is ambiguous. Never send a second click in that case.
    func pressAccessible() -> Bool {
        guard ZenPermissions.live.isTrusted else { return false }
        if let element {
            let result = AXUIElementPerformAction(element,kAXPressAction as CFString)
            return result == .success || result == .cannotComplete
        }
        let root = AXUIElementCreateApplication(pid)
        ZenAX.setTimeout(0.15, on: root)
        guard let bar = ZenAX.element(root, kAXExtrasMenuBarAttribute) else { return false }
        ZenAX.setTimeout(0.15, on: bar)
        guard let children = ZenAX.attribute(bar, kAXChildrenAttribute) as? [AXUIElement] else { return false }
        for element in children {
            ZenAX.setTimeout(0.06, on: element)
            var origin = CGPoint.zero
            guard let position = ZenAX.attribute(element, kAXPositionAttribute),
                  CFGetTypeID(position) == AXValueGetTypeID(),
                  AXValueGetValue(position as! AXValue,.cgPoint,&origin),
                  abs(origin.x - frame.minX) <= 2, abs(origin.y - frame.minY) <= 2 else { continue }
            guard ZenPermissions.live.isTrusted else { return false }
            let result = AXUIElementPerformAction(element,kAXPressAction as CFString)
            return result == .success || result == .cannotComplete
        }
        return false
    }

    func openWindows() -> Set<UInt32> {
        let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(rows.compactMap { row -> UInt32? in
            guard row[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let layer = row[kCGWindowLayer as String] as? Int, layer != 25, layer > 0 else { return nil }
            return row[kCGWindowNumber as String] as? UInt32
        })
    }
}

// An icon receives a borrowed menu on its left. With both icons turned
// off, use the right edge of the existing divider. Its center is offscreen.
struct MenuAnchor {
    let item: Item
    let left: Bool

    init(icon: Item) {
        item = icon
        left = true
    }

    init?(rows: [Item], iconID: CGWindowID?, boundary: Item) {
        guard boundary.pid == getpid(), !boundary.frame.isEmpty else { return nil }
        if let iconID {
            guard let icon = rows.first(where: { $0.id == iconID && $0.pid == getpid() && $0.visible }),
                  abs(icon.point.y - boundary.point.y) < 5,
                  icon.frame.minX >= boundary.frame.maxX - 1 else { return nil }
            item = icon
            left = true
        } else {
            item = boundary
            left = false
        }
    }

    // The folded window may extend across multiple displays. Validate its
    // landing edge instead of accepting a stale or adjacent screen's window.
    func isOnDisplay(_ display: BarDisplay, boundary: Item) -> Bool {
        let edge = CGPoint(x: boundary.frame.maxX, y: boundary.point.y)
        return display.bounds.contains(edge) && display.bounds.contains(CGPoint(x: reference.midX, y: reference.midY))
    }

    var reference: CGRect {
        left ? item.frame : CGRect(x: item.frame.maxX, y: item.frame.minY, width: 1, height: item.frame.height)
    }
}

extension Item {
    @MainActor
    func reachable(beside handle: MenuAnchor) -> Bool {
        guard visible, !handle.left || handle.item.visible,
              let top = NSScreen.screens.first?.frame.maxY else { return false }
        return NSScreen.screens.contains { screen in
            BarDisplay(frame: screen.frame, right: screen.auxiliaryTopRightArea, desktopTop: top)
                .canOpen(frame, beside: handle.reference)
        }
    }
}
