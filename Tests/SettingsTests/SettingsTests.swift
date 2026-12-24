import ZenCompatibility
import SwiftUI
import XCTest
import ZenSnapshots
import ZenSystem
import ZenUI
@testable import BarModule

final class SettingsTests: XCTestCase {
    @MainActor func testMenuPolicyPreservesRecoveryAndRejectsUnknownSystems() {
        for major in [14, 15, 26, 27, 28] {
            let services = ZenServices(previewLogin: .off, trusted: false, updates: .unavailable)
            let model = Manager(preview: services, os: ZenOSVersion(major, 1))
            let allowed = [15, 26].contains(major)
            XCTAssertEqual(model.supported, allowed)
            XCTAssertEqual(model.menuAccess, allowed ? .needsAccessibility : .unsupportedSystem)
            XCTAssertFalse(model.canManage)
            model.hidden = ["saved": "Saved icon"]
            XCTAssertEqual(model.showsHidingControls, allowed)
            if !allowed {
                model.pause = .manual
                model.resume()
                model.tick()
                model.refresh()
                XCTAssertTrue(model.paused)
                XCTAssertEqual(model.hidden, ["saved": "Saved icon"])
                XCTAssertTrue(model.tiles.isEmpty)
                model.closePanel = { XCTFail("Unsupported systems must not prompt for access") }
                model.permissions()
            }
            model.trusted = true
            XCTAssertEqual(model.canManage, allowed)
            model.emergencyAvailable = false
            XCTAssertFalse(model.canManage)
            model.emergencyAvailable = true
            model.trusted = false
            XCTAssertFalse(model.canManage)
        }
    }

    @MainActor func testUnsupportedCallbacksCannotChangeSavedLayout() throws {
        let domain = "BarZenTests." + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { preferences.removePersistentDomain(forName: domain) }
        let savedOrder = ["first", "second"]
        let savedHidden = ["first": "First"]
        preferences.set(savedOrder, forKey: "order")
        preferences.set(savedHidden, forKey: "hidden")
        preferences.set(false, forKey: "paused")
        let services = ZenServices(previewLogin: .off, trusted: true, updates: .unavailable)
        let model = Manager(preview: services, os: ZenOSVersion(27), defaults: preferences)
        let first = Tile(id: "first", name: "First", icon: NSImage(size: NSSize(width: 16, height: 16)), keys: [1])
        model.tiles = [first, Tile(id: "second", name: "Second", icon: first.icon, keys: [2])]
        model.order = savedOrder
        model.hidden = savedHidden

        // Even a callback outside the visible UI must respect the OS policy.
        var completions = 0
        model.reorder("first", "second")
        model.toggle(first)
        model.placeTile(first, hidden: false, onto: "second")
        model.recover(.shutdown) { completions += 1 }
        model.screenChanged()

        XCTAssertEqual(completions, 1)
        XCTAssertFalse(model.busy)
        XCTAssertFalse(model.paused)
        XCTAssertEqual(model.generation, 0)
        XCTAssertEqual(model.order, savedOrder)
        XCTAssertEqual(model.hidden, savedHidden)
        XCTAssertEqual(preferences.stringArray(forKey: "order"), savedOrder)
        XCTAssertEqual(preferences.dictionary(forKey: "hidden") as? [String: String], savedHidden)
        XCTAssertEqual(preferences.object(forKey: "paused") as? Bool, false)
    }

    @MainActor func testSystemFooterRespondsToSavedIconsOnlyOnSupportedSystems() throws {
        // A single action in the footer can fall below the full-window comparison threshold.
        for major in [26, 27] {
            let services = ZenServices(previewLogin: .off, trusted: true, updates: .automatic)
            let model = Manager(preview: services, os: ZenOSVersion(major))
            let footer = BarSettings(model: model, initial: .system)
                .frame(width: ZenMetrics.settingsWidth, height: ZenMetrics.footerHeight, alignment: .bottom)
                .clipped()
            for dark in [false, true] {
                model.hidden = [:]
                let empty = try ZenSnapshot.render(footer, dark: dark)
                model.hidden = ["saved": "Saved icon"]
                let saved = try ZenSnapshot.render(footer, dark: dark)
                if major == 27 {
                    try ZenSnapshot.compare(saved, to: empty)
                } else {
                    XCTAssertThrowsError(try ZenSnapshot.compare(saved, to: empty)) { error in
                        guard case ZenSnapshot.Failure.mismatch = error else {
                            return XCTFail("Expected the hiding action to appear, got \(error)")
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testSettingsInBothAppearances() throws {
        _ = NSApplication.shared
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("References")
        let record = ProcessInfo.processInfo.environment["ZEN_RECORD_SNAPSHOTS"] == "1"
        let services = ZenServices(previewLogin: .on, trusted: true, updates: .automatic)
        let model = Manager(preview: services)
        let samples = [("Wi-Fi", "wifi"), ("Battery", "battery.100"), ("Focus", "moon.fill"),
                       ("AirDrop", "airplayaudio"), ("Display", "display"), ("Sound", "speaker.wave.2")]
        model.tiles = samples.map { name, symbol in
            Tile(id: "com.apple.menuextra." + symbol, name: name,
                 icon: NSImage(systemSymbolName: symbol, accessibilityDescription: name)!, keys: [1])
        }
        for tile in model.tiles.suffix(3) { model.hidden[tile.id] = tile.name }
        for (tab, name) in [(ZenSection.primary, "layout"), (.system, "system")] {
            let view = BarSettings(model: model, initial: tab)
            try ZenSnapshot.verify(view, name: name, directory: directory, record: record)
        }
    }
}
