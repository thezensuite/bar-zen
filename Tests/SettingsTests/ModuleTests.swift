import XCTest
import ZenModule
import ZenSystem
@testable import BarModule

final class ModuleTests: XCTestCase {
    @MainActor func testUpdateRestartIsScopedToRunningSuiteSession() {
        let center = NotificationCenter()
        let restart = UpdateRestart(center: center)
        let name = Notification.Name("com.thezensuite.ZenSuite.willRestartForUpdate.v1")
        restart.start(standalone: true)
        center.post(name: name, object: nil)
        XCTAssertFalse(restart.requested)
        restart.start(standalone: false)
        center.post(name: name, object: nil)
        restart.stop()
        XCTAssertTrue(restart.requested)
        restart.start(standalone: false)
        restart.stop()
        center.post(name: name, object: nil)
        XCTAssertFalse(restart.requested)
    }

    @MainActor func testMenuIconNegotiationIsScopedToEmbeddedSession() {
        let center = NotificationCenter()
        let preference = MenuIconPreference(center: center)
        var choices = [Bool]()
        func send(_ value: Bool) -> Bool {
            let request: NSMutableDictionary = ["visible": value]
            center.post(name: Notification.Name("com.thezensuite.BarZen.menuIcon.v1"), object: request)
            return request["handled"] as? Bool == true
        }
        preference.start(standalone:true) { _, _ in XCTFail("Standalone icon must remain visible") }
        XCTAssertFalse(send(false))
        preference.start(standalone:false) { visible, _ in choices.append(visible) }
        XCTAssertTrue(choices.isEmpty)
        XCTAssertTrue(send(false))
        XCTAssertTrue(send(true))
        preference.stop()
        XCTAssertFalse(send(false))
        XCTAssertEqual(choices, [false, true])
    }

    @MainActor func testInertRegistration() async throws {
        let module = BarModule()
        let services = ZenServices(previewLogin: .off, trusted: false, updates: .unavailable)
        let host = try ZenModuleHost(modules: [module], services: services)
        XCTAssertEqual(module.id, "com.thezensuite.BarZen")
        XCTAssertEqual(module.name, "BarZen")
        XCTAssertFalse(host.isEnabled(module.id))
        XCTAssertNil(host.settingsView(for: module.id))
        try await host.disable(module.id)
        await host.shutdown()
    }
}
