import Foundation

// This process-local signal carries no item, window or user information.
@MainActor
enum SuiteAction {
    private static let signal = Notification.Name("com.thezensuite.usage.v1")

    // Avoid additional system reads when the host has no active listener.
    static var requested: Bool {
        guard Bundle.main.bundleIdentifier == "com.thezensuite.ZenSuite" else { return false }
        let query: NSMutableDictionary = ["tool": "BarZen"]
        NotificationCenter.default.post(name: signal, object: query)
        return query["enabled"] as? Bool == true
    }

    static func completed(_ verified: Bool, bundle: String? = Bundle.main.bundleIdentifier,
                          center: NotificationCenter = .default) {
        guard verified, bundle == "com.thezensuite.ZenSuite" else { return }
        let result: NSMutableDictionary = ["tool": "BarZen", "completed": true]
        center.post(name: signal, object: result)
    }
}
