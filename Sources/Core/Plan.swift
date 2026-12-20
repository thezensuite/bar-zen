import Foundation
import CoreGraphics

public struct Slot: Equatable {
    public let id: UInt32
    public let owner: String?
    public let left: Bool
    public init(_ id: UInt32, _ owner: String?, left: Bool) {
        self.id = id
        self.owner = owner
        self.left = left
    }
}

public enum Step: Equatable {
    case move(UInt32, left: Bool)
    case stop
    case collapse
    case expand
}

// Only fold after a fresh scan proves every item on the left belongs there.
public func plan(_ slots: [Slot], hiding: Set<String>) -> Step {
    // Moving the nearest item to the front of the visible group preserves
    // launch order. Verify the entire hidden side before moving anything.
    var reveal: UInt32?
    for item in slots where item.left {
        guard let key = item.owner else { return .stop }
        if !hiding.contains(key) { reveal = item.id }
    }
    if let reveal { return .move(reveal, left:false) }
    for item in slots where !item.left {
        if let key = item.owner, hiding.contains(key) { return .move(item.id, left: true) }
    }
    return slots.contains(where: { $0.left }) ? .collapse : .expand
}

public func reordered(_ ids: [String], moving source: String, onto target: String) -> [String] {
    guard let i = ids.firstIndex(of: source), let j = ids.firstIndex(of: target) else { return ids }
    var result = ids
    result.remove(at: i)
    result.insert(source, at: j)
    return result
}

// Keep the divider folded while a single item is on loan to an open menu.
public struct MenuLifetime {
    public init() {}
    private var seen = false
    private var missing = 0

    public mutating func shouldReturn(visible: Bool, elapsed: TimeInterval) -> Bool {
        if visible {
            seen = true
            missing = 0
            return false
        }
        missing += 1
        // Allow one empty sample while a submenu replaces its parent.
        return seen ? missing >= 2 : elapsed >= 1.2
    }
}

// Control Center retains offscreen windows at stale coordinates. Real status
// slots on the same bar cannot occupy the same space as a placed neighbor.
public func isIdleModule(owner: String?, visible: Bool, identified: Bool,
                         frame: CGRect, placed: [CGRect]) -> Bool {
    guard owner == "com.apple.controlcenter", !visible, !identified else { return false }
    return placed.contains { other in
        let overlap = frame.intersection(other)
        return !overlap.isNull && overlap.width > 2 && overlap.height > 2
    }
}

// WindowServer and Accessibility publish a moved button on separate frames.
// Bound retries so a genuinely unknown item still prevents folding.
public struct PlacementCheck {
    private var retries = 0
    public init() {}

    public mutating func confirmed(_ step: Step) -> Step? {
        if step == .stop && retries < 4 {
            retries += 1
            return nil
        }
        retries = 0
        return step
    }
}

// Reconcile positions even when every window ID is unchanged. A folded bar
// must also hide an item that macOS has made visible at its old coordinates.
public func placementMismatch(_ slot: Slot, visible: Bool, hiding: Set<String>,
                              skipping: Set<UInt32>) -> Bool {
    guard let key = slot.owner else { return false }
    if !hiding.contains(key) { return slot.left }
    return !skipping.contains(slot.id) && (!slot.left || visible)
}

// When the target itself refuses a drag, slide its nearest visible neighbour
// past it, then rescan. This preserves the order of all remaining visible items.
public struct Bypass {
    private var tried = [UInt32: Set<UInt32>]()
    public init() {}

    public mutating func next(target: UInt32, divider: UInt32, between: [Slot],
                              hiding: Set<String>) -> UInt32? {
        guard between.allSatisfy({ slot in
            guard let key = slot.owner else { return false }
            return !slot.left && !hiding.contains(key) && !key.hasPrefix("com.apple.")
        }) else { return nil }
        let source = between.last?.id ?? divider
        guard source != target, tried[target, default: []].insert(source).inserted else { return nil }
        return source
    }
}

// A monitor change can outlast a divider reset. Retry only a layout-related
// pause, once per failure, and only after two identical, safe inventories.
public struct LayoutRecovery {
    public private(set) var waiting = false
    private var previous: [Slot]?
    private var remaining = 2

    public init() {}

    public mutating func interrupted() {
        previous = nil
        waiting = remaining > 0
    }

    public mutating func ready(_ slots: [Slot]?, hiding: Set<String>, repairable: Set<UInt32> = []) -> Bool {
        guard waiting, let slots, !slots.isEmpty,
              slots.allSatisfy({ slot in
                  !slot.left || slot.owner.map { hiding.contains($0) || repairable.contains(slot.id) } == true
              })
        else {
            previous = nil
            return false
        }
        guard previous == slots else { previous = slots; return false }
        previous = nil
        remaining -= 1
        waiting = false
        return true
    }
}

// macOS can put a newly launched app to the left of every folded icon.
// Only move an untracked, identified window if the whole row from it to the
// divider is contiguous. Stale windows can have the same layer and height.
public func isAttachedToDivider(_ item: CGRect, divider: CGRect, row: [CGRect]) -> Bool {
    guard !item.isEmpty, !divider.isEmpty, abs(item.midY - divider.midY) < 5,
          item.maxX <= divider.minX + 1 else { return false }
    var edge = item.maxX
    let between = row.filter {
        abs($0.midY - divider.midY) < 5 && $0.midX > item.midX && $0.midX < divider.minX
    }.sorted { $0.minX < $1.minX }
    for frame in between {
        guard !frame.isEmpty, abs(frame.minX - edge) <= 1 else { return false }
        edge = frame.maxX
    }
    return abs(edge - divider.minX) <= 1
}

public struct Arrival {
    public let id: UInt32
    public let frame: CGRect
    public let visible: Bool
    public let eligible: Bool

    public init(_ id: UInt32, frame: CGRect, visible: Bool, eligible: Bool) {
        self.id = id
        self.frame = frame
        self.visible = visible
        self.eligible = eligible
    }

    public func attached(to divider: CGRect, in left: [Arrival]) -> Bool {
        guard !left.contains(where: { other in
            other.id != id && other.frame.intersection(frame).width > 1
        }) else { return false }
        return isAttachedToDivider(frame, divider:divider, row:left.map(\.frame))
    }
}

public enum ArrivalRepair: Equatable {
    case shiftDivider(before: UInt32)
    case reveal
}

// A launch can register the status window before the app is processing
// mouse events. Retry on a fresh scan and bound retries per window.
public struct ArrivalCheck {
    private var attempts = [UInt32:Int]()
    private var shifted = false
    public init() {}

    // Input is the sorted hidden side, including ineligible neighbors.
    // At startup one move of our own divider can free a whole visible run.
    // If macOS ignores it, rescan and try the individual window instead.
    public mutating func repair(_ id: UInt32, folded: Bool, divider: CGRect,
                                left: [Arrival]) -> ArrivalRepair? {
        guard let item = left.first(where: { $0.id == id }), item.eligible,
              item.visible != folded else { return nil }
        guard item.attached(to:divider, in:left) else { return nil }
        if !folded, !shifted, left.last?.id == id {
            let run = left.reversed().prefix { $0.visible && $0.eligible }
            if let first = run.last, first.attached(to:divider, in:left) {
                shifted = true
                return .shiftDivider(before:first.id)
            }
        }
        return reserveAttempt(id) ? .reveal : nil
    }

    public mutating func canReveal(_ id: UInt32, frame: CGRect, divider: CGRect, row: [CGRect]) -> Bool {
        isAttachedToDivider(frame, divider:divider, row:row) && reserveAttempt(id)
    }

    public func exhausted(_ id: UInt32) -> Bool { attempts[id, default:0] >= 3 }

    private mutating func reserveAttempt(_ id: UInt32) -> Bool {
        guard !exhausted(id) else { return false }
        attempts[id, default:0] += 1
        return true
    }
}

public func canStartDrag(buttonsDown: Bool, modifiersDown: Bool, idle: TimeInterval,
                         automatic: Bool = false, motionAndTypingIdle: TimeInterval = .infinity) -> Bool {
    // Allow a short break in ordinary typing or pointer movement. Clicks,
    // scrolling, drags and modifier transitions keep the longer safety margin.
    !buttonsDown && !modifiersDown && idle >= (automatic ? 0.8 : 0.2) && motionAndTypingIdle >= 0.2
}
