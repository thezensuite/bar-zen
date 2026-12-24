import XCTest
import Policy
import ZenCompatibility
import ZenSystem
@testable import BarModule

final class StartupRestoreTests: XCTestCase {
    private func preferences() throws -> UserDefaults {
        let name = "BarZenTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return defaults
    }

    @MainActor private func launch(_ defaults: UserDefaults, trusted: Bool = true) -> Manager {
        let services = ZenServices(previewLogin: .off, trusted: trusted, updates: .automatic)
        let model = Manager(preview: services, os: ZenOSVersion(15), defaults: defaults)
        model.hidden = ["fixture": "Fixture"]
        model.pause = Manager.Pause.saved(in: defaults)
        model.prepareForLaunch()
        model.refresh()
        return model
    }

    func testStartupWaitsForMatchingOwnersOrderAndSidesAndYieldsOnChurn() {
        var scan = StartupScan()
        let a = Slot(1, "a", left: false)
        let b = Slot(2, "b", left: false)
        XCTAssertEqual(scan.observe([a, b]), .wait)
        XCTAssertEqual(scan.observe([b, a]), .wait)
        XCTAssertEqual(scan.observe([Slot(2, "c", left: false), a]), .wait)
        let settled = [Slot(2, "c", left: true), a]
        XCTAssertEqual(scan.observe(settled), .wait)
        XCTAssertEqual(scan.observe(settled), .ready)
        var changing = StartupScan()
        for id in 1...8 {
            XCTAssertEqual(changing.observe([Slot(UInt32(id), "a", left: false)]), id == 8 ? .deferPass : .wait)
        }
    }

    @MainActor func testUncleanHostExitRestoresWithoutOverridingSavedPause() throws {
        let defaults = try preferences()
        defaults.set(true, forKey: "unclean")
        let app = launch(defaults)
        app.automaticInputReady = { false }
        app.applySavedLayout()
        XCTAssertFalse(app.paused)
        XCTAssertEqual(app.layoutDelay, .input)
        app.recover(.manual)
        let relaunched = launch(defaults)
        relaunched.automaticInputReady = { false }
        relaunched.applySavedLayout()
        XCTAssertTrue(relaunched.paused)
        XCTAssertNil(relaunched.layoutDelay)
        XCTAssertNil(relaunched.message)
        XCTAssertEqual(relaunched.hidden, app.hidden)
    }

    @MainActor func testOnlyConsecutiveInterruptedRestoresBlockUntilExplicitResume() throws {
        let defaults = try preferences()
        // Drop each instance without end(), as if its host died mid-pass.
        for _ in 0..<2 {
            var startup = StartupRestore()
            XCTAssertTrue(startup.prepare(defaults, enabled: true))
            startup.begin(defaults)
            startup.begin(defaults)
        }
        for _ in 0..<2 {
            let app = launch(defaults)
            XCTAssertTrue(app.paused)
            XCTAssertTrue(app.message?.contains("Safe mode") == true)
            XCTAssertFalse(defaults.bool(forKey: "paused"))
            app.applySavedLayout()
            XCTAssertNil(app.layoutDelay)
        }
        let retry = launch(defaults)
        retry.resume()
        XCTAssertFalse(retry.paused)
        XCTAssertFalse(launch(defaults).paused)
    }

    func testCompletionAndCancellationClearTheMarker() throws {
        let defaults = try preferences()
        for _ in 0..<4 {
            var startup = StartupRestore()
            XCTAssertTrue(startup.prepare(defaults, enabled: true))
            startup.begin(defaults)
            startup.end(defaults, retry: true)
            XCTAssertTrue(startup.isPending)
            startup.begin(defaults)
            startup.end(defaults)
            XCTAssertFalse(startup.isPending)
            startup.begin(defaults)
            XCTAssertNil(defaults.object(forKey: "startupRestoreAttempt"))
        }
    }

    func testWaitingForInputDoesNotCountAsRestoring() throws {
        let defaults = try preferences()
        for _ in 0..<3 {
            var interrupted = StartupRestore()
            XCTAssertTrue(interrupted.prepare(defaults, enabled: true))
            interrupted.begin(defaults)
            var waiting = StartupRestore()
            XCTAssertTrue(waiting.prepare(defaults, enabled: true))
            XCTAssertTrue(waiting.isPending)
            XCTAssertNil(defaults.object(forKey: "startupRestoreAttempt"))
        }
    }

    @MainActor func testDeniedAccessDefersUntilAccessReturns() throws {
        let defaults = try preferences()
        defaults.set(true, forKey: "unclean")
        let denied = launch(defaults, trusted: false)
        XCTAssertEqual(denied.pause, .unavailable)
        XCTAssertFalse(launch(defaults).paused)
        denied.automaticInputReady = { false }
        denied.readAccess = { true }
        denied.tick()
        XCTAssertFalse(denied.paused)
        XCTAssertEqual(denied.layoutDelay, .input)
    }

    @MainActor func testOnlyManualPauseSurvivesUpdateAndRestoredAccess() throws {
        let defaults = try preferences()
        defaults.set(true, forKey: "paused")
        defaults.set(2, forKey: "startupRestoreAttempt")
        let migrated = launch(defaults)
        XCTAssertFalse(migrated.paused)
        XCTAssertFalse(defaults.bool(forKey: "paused"))
        for cause in [Manager.Pause.layout, .unavailable, .shutdown] {
            migrated.recover(cause)
            XCTAssertFalse(launch(defaults).paused)
        }
        migrated.recover(.manual)
        defaults.set("older/plugin.dylib", forKey: "startupRestoreBuild")
        let updated = launch(defaults, trusted: false)
        updated.setShortcutAvailable(false)
        updated.readAccess = { true }
        updated.setShortcutAvailable(true)
        updated.tick()
        updated.recover(.layout)
        XCTAssertEqual(updated.pause, .manual)
        updated.recover(.shutdown)
        let next = launch(defaults)
        XCTAssertEqual(next.pause, .manual)
        next.resume()
        XCTAssertFalse(launch(defaults).paused)
    }

    @MainActor func testShortcutConflictAtLaunchRetriesWithoutLosingManualPause() throws {
        let defaults = try preferences()
        let model = launch(defaults)
        model.setShortcutAvailable(false)
        model.tick()
        XCTAssertEqual(model.pause, .unavailable)
        XCTAssertFalse(launch(defaults).paused)
        model.automaticInputReady = { false }
        model.setShortcutAvailable(true)
        model.tick()
        XCTAssertFalse(model.paused)
        XCTAssertEqual(model.layoutDelay, .input)
        model.setShortcutAvailable(false)
        model.recover(.manual)
        model.setShortcutAvailable(true)
        model.tick()
        XCTAssertEqual(launch(defaults).pause, .manual)
    }

    func testHostAndPluginUpdatesEachResetOnlyTheInterruptedBuild() throws {
        let defaults = try preferences()
        for build in ["1008/BarZen-1.dylib", "1008/BarZen-2.dylib", "1009/BarZen-2.dylib"] {
            for _ in 0..<2 {
                var attempt = StartupRestore()
                XCTAssertTrue(attempt.prepare(defaults, enabled: true, build: build))
                attempt.begin(defaults)
            }
            var blocked = StartupRestore()
            XCTAssertFalse(blocked.prepare(defaults, enabled: true, build: build))
        }
    }
}
