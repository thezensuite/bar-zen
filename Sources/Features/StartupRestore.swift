import Foundation
import Policy

/// An unclean exit anywhere in the Suite says nothing about BarZen. Leave a
/// marker only while applying the initial layout, scoped to this host's defaults.
struct StartupRestore {
    private static let key = "startupRestoreAttempt"
    private static let buildKey = "startupRestoreBuild"

    // The Suite executable and the BarZen plugin can update independently.
    // Installed plugins have a versioned, digest-qualified file name. Keep
    // only that name and the host build, never the user's installation path.
    static var currentBuild: String {
        let host = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        var info = Dl_info()
        guard dladdr(#dsohandle, &info) != 0, let path = info.dli_fname else { return host }
        return host + "/" + URL(fileURLWithPath: String(cString: path)).lastPathComponent
    }

    private enum Phase {
        case idle, pending(Int), applying(Int), safeMode
    }
    private var phase = Phase.idle

    var isPending: Bool {
        if case .pending = phase { return true }
        return false
    }

    /// Consume the previous attempt before waiting for input or the menu bar.
    /// A second interrupted restore stays blocked until an explicit resume.
    mutating func prepare(_ defaults: UserDefaults, enabled: Bool,
                          build: String = Self.currentBuild) -> Bool {
        if defaults.string(forKey: Self.buildKey) != build {
            defaults.removeObject(forKey: Self.key)
            defaults.set(build, forKey: Self.buildKey)
        }
        let previous = max(0, defaults.integer(forKey: Self.key))
        if enabled && previous >= 2 {
            phase = .safeMode
            return false
        }
        if previous > 0 { defaults.removeObject(forKey: Self.key) }
        phase = enabled ? .pending(previous) : .idle
        return true
    }

    mutating func begin(_ defaults: UserDefaults) {
        guard case .pending(let previous) = phase else { return }
        phase = .applying(previous)
        defaults.set(previous + 1, forKey: Self.key)
        defaults.synchronize()
    }

    /// Deferrals and display changes are not crashes. A later pass in this
    /// session continues the same attempt rather than spending another one.
    mutating func end(_ defaults: UserDefaults, retry: Bool = false) {
        switch phase {
        case .applying(let previous):
            defaults.removeObject(forKey: Self.key)
            defaults.synchronize()
            phase = retry ? .pending(previous) : .idle
        case .pending where !retry:
            phase = .idle
        default:
            break
        }
    }

    mutating func resume(_ defaults: UserDefaults) {
        guard case .safeMode = phase else { return }
        defaults.removeObject(forKey: Self.key)
        phase = .pending(0)
    }
}

/// Require the same window IDs, owners, order and divider sides twice before
/// the first move. Yield to the normal timer if items keep arriving at login.
struct StartupScan {
    enum Decision { case wait, ready, deferPass }
    private var previous: [Slot]?
    private var remaining = 8

    mutating func observe(_ slots: [Slot]) -> Decision {
        if previous == slots { return .ready }
        previous = slots
        remaining -= 1
        return remaining > 0 ? .wait : .deferPass
    }
}

// A restored group can span the notch. Move our own divider to its
// visible edge instead of moving each icon across an already ordered row.
// Only cross a contiguous, fully identified group. Rescan before folding.
extension StartupScan {
    static func groupEnd(_ rows: [Item], boundary: Item, hiding: Set<String>,
                         display: BarDisplay) -> Item? {
        let group = rows.prefix { $0.key.map(hiding.contains) == true }
        guard group.count > 1, let first = group.first, let last = group.last, last.visible,
              display.bounds.contains(boundary.point), display.bounds.contains(first.point),
              display.bounds.contains(last.point), last.frame.minX >= (display.rightEdgeArea ?? display.bounds).minX,
              last.frame.minX >= boundary.frame.maxX - 1,
              !rows.dropFirst(group.count).contains(where: { $0.key.map(hiding.contains) == true })
        else { return nil }
        var edge = min(first.frame.minX, boundary.frame.minX)
        for item in group {
            guard abs(item.point.y - boundary.point.y) < 5 else { return nil }
            if abs(edge - boundary.frame.minX) <= 1 { edge = boundary.frame.maxX }
            guard abs(item.frame.minX - edge) <= 1 else { return nil }
            edge = item.frame.maxX
        }
        return last
    }
}
