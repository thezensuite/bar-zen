import XCTest
import SwiftUI
import Policy
import ZenCompatibility
import ZenSnapshots
import ZenSystem
@testable import BarModule

final class LayoutRecoveryTests: XCTestCase {
    @MainActor private func fixture() throws -> Manager {
        let domain = "BarZenTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        addTeardownBlock { UserDefaults(suiteName: domain)?.removePersistentDomain(forName: domain) }
        let services = ZenServices(previewLogin: .off, trusted: true, updates: .automatic)
        let model = Manager(preview: services, os: ZenOSVersion(26), defaults: defaults)
        let icon = try XCTUnwrap(NSImage(systemSymbolName: "bolt.circle", accessibilityDescription: nil))
        model.tiles = [
            Tile(id: "a", name: "First", icon: icon, keys: [1, 2]),
            Tile(id: "b", name: "Second", icon: icon, keys: [3]),
            Tile(id: "c", name: "Third", icon: icon, keys: [4]),
            Tile(id: "d", name: "Unavailable Sample Application", icon: icon, keys: [])
        ]
        model.hidden = ["a": "First", "b": "Second"]
        model.order = ["a", "b", "c"]
        model.folded = true
        return model
    }

    @MainActor func testRetryRemovesOnlyFailedSiblingsOfOneApp() throws {
        let model = try fixture()
        model.failedOwners = [1: "a", 2: "a", 3: "b", 4: "c"]
        let initial = model.currentLayout
        XCTAssertEqual(model.issue(for: model.tiles[0]), .visible)
        XCTAssertEqual(model.issue(for: model.tiles[2]), .order)
        XCTAssertEqual(model.issue(for: model.tiles[3]), .unavailable)
        model.retry(model.tiles[0])
        XCTAssertEqual(model.skipped, [3, 4])
        XCTAssertNil(model.issue(for: model.tiles[0]))
        XCTAssertEqual(model.currentLayout, initial)
        XCTAssertTrue(model.folded)
        model.activeMenu = true
        model.retry(model.tiles[1])
        XCTAssertEqual(model.skipped, [3, 4])
    }

    @MainActor func testHiddenEditsNeverAdoptUnrelatedNewVisibleOwners() throws {
        let model = try fixture()
        model.customLayout = true
        model.order = ["a", "b", model.handleKey]
        let newcomer = Tile(id: "newcomer", name: "Extra", icon: model.tiles[0].icon, keys: [5])
        model.tiles.append(newcomer)
        model.placeTile(model.tiles[2], hidden: true, onto: nil)
        XCTAssertEqual(model.order, ["a", "b", model.handleKey, "c"])
        model.reorder("b", "a")
        XCTAssertEqual(model.order, ["b", "a", model.handleKey, "c"])
        XCTAssertFalse(model.order.contains(newcomer.id))
    }

    @MainActor func testReusedWindowIDDoesNotRetryAnotherOwner() throws {
        let model = try fixture()
        model.failedOwners = [1: "another.app"]
        XCTAssertNil(model.issue(for: model.tiles[0]))
        model.retry(model.tiles[0])
        XCTAssertEqual(model.failedOwners, [1: "another.app"])
    }

    @MainActor func testManualPauseSurvivesEveryEditAndDisplayChange() throws {
        let model = try fixture()
        model.recover(.manual)
        let generation = model.generation
        model.placeTile(model.tiles[2], hidden: true, onto: "a")
        model.placeTile(model.tiles[1], hidden: false, onto: nil)
        model.reorder("c", "a")
        model.toggle(model.tiles[0])
        model.screenChanged()
        XCTAssertTrue(model.paused)
        XCTAssertTrue(model.defaults.bool(forKey: "paused"))
        XCTAssertEqual(model.defaults.dictionary(forKey: "hidden") as? [String:String], ["c":"Third"])
        XCTAssertEqual(model.defaults.stringArray(forKey: "order"), model.order)
        XCTAssertFalse(model.folded)
        XCTAssertFalse(model.busy)
        XCTAssertEqual(model.generation, generation)
        model.resume()
        XCTAssertFalse(model.paused)
        XCTAssertFalse(model.defaults.bool(forKey: "paused"))
    }

    @MainActor func testRevocationCancelsWorkExactlyOnceRegardlessOfObserverOrder() throws {
        for refreshFirst in [false, true] {
            let model = try fixture()
            let initial = model.currentLayout
            model.busy = true
            model.activeMenu = true
            model.readAccess = { false }
            if refreshFirst { model.refresh() }
            model.tick()
            model.refresh()
            XCTAssertEqual(model.generation, 1)
            XCTAssertFalse(model.trusted)
            XCTAssertTrue(model.paused)
            XCTAssertFalse(model.folded)
            XCTAssertFalse(model.activeMenu)
            XCTAssertFalse(model.busy)
            model.placeTile(model.tiles[0], hidden: false, onto: nil)
            model.toggle(model.tiles[0])
            model.resume()
            XCTAssertEqual(model.currentLayout, initial)
            model.setShortcutAvailable(false)
            model.readAccess = { true }
            model.tick()
            XCTAssertFalse(model.canManage)
            XCTAssertEqual(model.pause, .unavailable)
            model.resume()
            XCTAssertTrue(model.paused)
            model.setShortcutAvailable(true)
            model.tick()
            XCTAssertFalse(model.paused)
            XCTAssertEqual(model.currentLayout, initial)
        }
    }

    @MainActor func testPauseWithoutSelectionsCanBeResumedAfterEditing() throws {
        let model = try fixture()
        model.recover(.manual)
        model.toggle(model.tiles[0])
        model.toggle(model.tiles[1])
        XCTAssertTrue(model.hidden.isEmpty)
        XCTAssertTrue(model.showsHidingControls)
        model.placeTile(model.tiles[2], hidden: true, onto: nil)
        XCTAssertTrue(model.paused)
    }

    private let slots = [Slot(1, "a", left: true), Slot(2, "a", left: true),
                         Slot(3, "b", left: true), Slot(4, "c", left: false)]

    @MainActor func testAddingHiddenTileKeepsFoldWhileWaitingAndMovesOnlyNewTile() throws {
        let model = try fixture()
        let previous = model.currentLayout
        model.rememberVerified(slots, visible: [4], ordered: true)
        model.automaticInputReady = { false }
        model.failedOwners = [3: "b", 4: "c"]
        model.placeTile(model.tiles[2], hidden: true, onto: "b")

        XCTAssertTrue(model.folded)
        XCTAssertFalse(model.busy)
        XCTAssertEqual(model.layoutDelay, .input)
        XCTAssertEqual(model.failedOwners, [3: "b"])
        XCTAssertEqual(model.order, ["a", "c", "b"])
        XCTAssertEqual(model.hidden["c"], "Third")
        XCTAssertEqual(SavedLayout.load(model.defaults), previous)
        XCTAssertFalse(model.resumePendingLayout())
        model.automaticInputReady = { true }
        XCTAssertTrue(model.resumePendingLayout())
        XCTAssertTrue(model.folded)
        XCTAssertEqual(plan(effectiveSlots(slots, skipping: model.skipped),
                            hiding: Set(model.hidden.keys)), .move(4, left: true))
    }

    @MainActor func testRapidHideEditsCoalesceAndPauseCancelsPendingPlacement() throws {
        let model = try fixture()
        model.hidden = ["a": "First"]
        model.automaticInputReady = { false }
        model.placeTile(model.tiles[1], hidden: true, onto: nil)
        model.placeTile(model.tiles[2], hidden: true, onto: nil)
        XCTAssertTrue(model.folded)
        XCTAssertEqual(model.layoutDelay, .input)
        XCTAssertEqual(model.defaults.dictionary(forKey: "hidden") as? [String: String],
                       ["a": "First", "b": "Second", "c": "Third"])
        model.recover(.manual)
        model.automaticInputReady = { true }
        XCTAssertNil(model.layoutDelay)
        XCTAssertFalse(model.resumePendingLayout())
        XCTAssertTrue(model.paused)
    }

    @MainActor func testInputDelayDoesNotAddAWarningRowToThePanel() throws {
        let model = try fixture()
        model.tiles.removeLast() // Exclude the unrelated offline tile.
        func height() -> CGFloat {
            NSHostingView(rootView: Dashboard(model: model, openSettings: {})).fittingSize.height
        }
        let normal = height()
        model.automaticInputReady = { false }
        model.applySavedLayout()
        XCTAssertEqual(model.layoutDelay, .input)
        XCTAssertEqual(height(), normal, accuracy: 1)
        model.failedOwners = [3: "b"]
        XCTAssertGreaterThan(height(), normal)
        model.recover(.manual)
    }

    @MainActor func testRestoreVerifiedLayoutAfterRestartPreservesPauseAndOtherSettings() throws {
        let model = try fixture()
        model.customLayout = true
        let original = model.currentLayout
        model.rememberVerified(slots, visible: [4], ordered: true)
        XCTAssertEqual(SavedLayout.load(model.defaults), original)
        model.recover(.manual)
        model.placeTile(model.tiles[2], hidden: true, onto: "b")
        model.defaults.set(50, forKey: "size")
        model.verifiedLayout = SavedLayout.load(model.defaults)
        XCTAssertTrue(model.canRestore)
        model.restoreVerified()
        XCTAssertEqual(model.currentLayout, original)
        XCTAssertTrue(model.defaults.bool(forKey: "paused"))
        XCTAssertEqual(model.defaults.integer(forKey: "size"), 50)
        XCTAssertFalse(model.canRestore)
    }

    @MainActor func testIncompletePlacementNeverReplacesLastGoodLayout() throws {
        let model = try fixture()
        let original = model.currentLayout
        model.rememberVerified(slots, visible: [4], ordered: true)
        model.order.reverse()
        for visibility: Set<UInt32> in [[1,4], [2,4], [3,4], []] {
            model.rememberVerified(slots, visible: visibility, ordered: true)
        }
        model.rememberVerified(slots, visible: [4], ordered: false)
        model.rememberVerified(slots + [Slot(5, nil, left: true)], visible: [4], ordered: true)
        model.rememberVerified(slots.filter { $0.owner != "b" }, visible: [4], ordered: true)
        model.failedOwners = [2: "a"]
        model.rememberVerified(slots, visible: [4], ordered: true)
        model.failedOwners = [:]
        model.folded = false
        model.rememberVerified(slots, visible: [4], ordered: true)
        XCTAssertEqual(SavedLayout.load(model.defaults), original)
        model.defaults.set(Data([0xFF]), forKey: "verifiedLayout")
        XCTAssertNil(SavedLayout.load(model.defaults))
    }

    @MainActor func testRevocationCancelsPendingDisplayChangeAndReschedulesOnIdle() async throws {
        let model = try fixture()
        model.screenChanged()
        let screenToken = model.generation
        XCTAssertTrue(model.busy)
        model.readAccess = { false }
        model.tick()
        XCTAssertGreaterThan(model.generation, screenToken)
        model.readAccess = { true }
        model.refresh()
        XCTAssertFalse(model.busy)
        XCTAssertTrue(model.paused)
        XCTAssertFalse(model.folded)
        XCTAssertFalse(model.defaults.bool(forKey: "paused"))
        model.automaticInputReady = { false }
        model.tick()
        XCTAssertFalse(model.paused)
        XCTAssertEqual(model.layoutDelay, .input)
    }

    @MainActor func testMissingAccessAtStartupOnlyPausesConfiguredLayouts() throws {
        let model = try fixture()
        model.trusted = false
        model.readAccess = { false }
        model.folded = false
        model.hidden = [:]
        model.refresh()
        XCTAssertFalse(model.paused)
        model.hidden = ["a": "First"]
        model.refresh()
        XCTAssertTrue(model.paused)
        model.readAccess = { true }
        model.tick()
        XCTAssertFalse(model.paused)
    }

    @MainActor func testDetachedDividerCanRetryWithOverflowAfterTwoMatchingScans() throws {
        var clipped = status(1, x: -40, visible: false)
        clipped.extra = try XCTUnwrap(SystemExtra(identifier: "com.apple.menuextra.wifi", label: nil))
        let suite = status(2, x: 42)
        XCTAssertNil(Manager.detachedRecoverySlots([clipped]))
        XCTAssertNil(Manager.detachedRecoverySlots([suite]))
        let slots = try XCTUnwrap(Manager.detachedRecoverySlots([clipped, suite]))
        var recovery = LayoutRecovery()
        recovery.interrupted()
        XCTAssertFalse(recovery.ready(slots, hiding: []))
        XCTAssertTrue(recovery.ready(slots, hiding: []))
    }

    @MainActor func testNeighborSurvivesIDChangesWithoutGuessingBetweenSiblings() throws {
        let old = Data(#"{"owner":"a","window":1,"next":2}"#.utf8)
        let legacy = try JSONDecoder().decode(Manager.Origin.self, from: old)
        let reused = Slot(2, "other", left: false)
        let moved = Slot(3, "b", left: false)
        let sibling = Slot(4, "b", left: false)
        XCTAssertEqual(legacy.neighbor(in: [reused]), 2)
        XCTAssertNil(legacy.neighbor(in: [moved]))
        let saved = Manager.Origin(owner: "a", window: 1, next: 2, nextOwner: "b")
        XCTAssertEqual(saved.neighbor(in: [reused, moved]), 3)
        XCTAssertNil(saved.neighbor(in: [reused, moved, sibling]))
        XCTAssertNil(saved.neighbor(in: [reused]))
        XCTAssertEqual(saved.neighbor(in: [Slot(2, "b", left: false), sibling]), 2)
    }

    @MainActor func testImportedLayoutWorksAcrossIndependentUpdates() throws {
        let model = try fixture()
        let old = "dev.chanjeon.CmdVZen"
        let new = "com.thezensuite.CmdVZen"
        model.hidden = [old: "CmdVZen", new: "CmdVZen"]
        model.order = [old, new, model.handleKey]
        model.customLayout = true
        for owner in [old, new] {
            let aliases = BundleMigration.dormantAliases(hidden: model.hidden, live: [owner])
            XCTAssertEqual(aliases[owner == old ? new : old], owner)
            XCTAssertTrue(model.currentLayout.matches([Slot(7, owner, left: true)], visible: [], folded: true))
        }
        let both = BundleMigration.dormantAliases(hidden: model.hidden, live: [old, new])
        XCTAssertNil(both[old])
        XCTAssertNil(both[new])
        let tile = Tile(id: new, name: "CmdVZen", icon: model.tiles[0].icon, keys: [7])
        model.tiles = [tile]
        model.toggle(tile)
        XCTAssertTrue(model.hidden.isEmpty)
    }

    @MainActor func testDormantPreferencesDoNotDisableRecoveryForActiveApps() throws {
        let model = try fixture()
        model.customLayout = true
        model.hidden["d"] = "Unavailable"
        model.order += ["d", "offline", model.handleKey]
        model.observeOwners(["a", "b", "c"])
        let original = model.currentLayout
        model.rememberVerified(slots, visible: [4], ordered: true)
        XCTAssertEqual(SavedLayout.load(model.defaults), original)
        model.observeOwners(["a", "b", "c", "d"])
        model.observeOwners(["a", "b", "c"])
        model.order.reverse()
        model.rememberVerified(slots, visible: [4], ordered: true)
        XCTAssertEqual(SavedLayout.load(model.defaults), original)
    }

    @MainActor func testNewlyMissingHiddenSelectionCannotReplaceSnapshotAfterRelaunch() throws {
        let model = try fixture()
        let original = model.currentLayout
        model.rememberVerified(slots, visible: [4], ordered: true)
        model.hidden["d"] = "Unavailable"
        model.observeOwners(["a", "b", "c"])
        model.rememberVerified(slots, visible: [4], ordered: true)
        XCTAssertEqual(SavedLayout.load(model.defaults), original)
    }

    @MainActor func testMissingVisibleOwnerCannotVerifyCustomOrder() throws {
        let model = try fixture()
        model.customLayout = true
        model.order.append("absent")
        model.rememberVerified(slots, visible: [4], ordered: true)
        XCTAssertNil(model.verifiedLayout)
    }

    private func status(_ id: UInt32, x: CGFloat, y: CGFloat = 0, width: CGFloat = 38,
                        visible: Bool = true, pid: pid_t = getpid()) -> Item {
        Item(id: id, pid: pid, app: nil, frame: CGRect(x: x, y: y, width: width, height: 37), visible: visible)
    }

    func testStartupDividerMovesOnlyAcrossOneIdentifiedGroup() throws {
        func icon(_ id: UInt32, _ x: CGFloat, visible: Bool = true, y: CGFloat = 0) -> Item {
            var item = status(id, x: x, y: y, visible: visible)
            item.extra = SystemExtra(identifier: "com.apple.menuextra.wifi", label: nil)
            return item
        }
        let wall = status(1, x: 38, width: 17, visible: false)
        let clipped = icon(2, 0, visible: false)
        let last = icon(3, 55)
        let unknown = status(4, x: 93)
        let hiding: Set<String> = [try XCTUnwrap(last.key)]
        let display = BarDisplay(frame: CGRect(x: 0, y: 0, width: 200, height: 100),
                                 right: CGRect(x: 50, y: 63, width: 150, height: 37), desktopTop: 100)
        func end(_ items: [Item], _ boundary: Item) -> UInt32? {
            StartupScan.groupEnd(items, boundary: boundary, hiding: hiding, display: display)?.id
        }
        XCTAssertEqual(end([clipped, last, unknown], wall), last.id)
        XCTAssertEqual(end([icon(5, 55, visible: false), icon(6, 93)], wall), 6)
        XCTAssertNil(end([last], wall))
        XCTAssertNil(end([icon(8, -38), clipped, last], wall))
        XCTAssertNil(end([clipped, last, unknown, icon(7, 131)], wall))
        XCTAssertNil(end([clipped, icon(3, 55, visible: false)], wall))
        XCTAssertNil(end([clipped, icon(3, 62)], wall))
        XCTAssertNil(end([clipped, icon(3, 55, y: 60)], wall))
        XCTAssertNil(end([clipped, last], status(1, x: 93)))
        XCTAssertNil(end([clipped, status(4, x: 55), icon(5, 93)], wall))
    }

    func testSuiteAndBarZenUseOnlyTheRequestedIcon() throws {
        let wall = status(1, x: -1993, width: 3040, visible: false)
        let suite = status(2, x: 1047)
        let own = status(3, x: 1085)
        for (rows, id) in [([suite, own], own.id), ([own], own.id), ([suite], suite.id)] {
            let anchor = try XCTUnwrap(MenuAnchor(rows: rows, iconID: id, boundary: wall))
            XCTAssertEqual(anchor.item.id, id)
            XCTAssertTrue(anchor.left)
            XCTAssertEqual(anchor.reference, anchor.item.frame)
        }
        for stale in [status(2, x: 1047, visible: false), status(2, x: 1047, pid: getpid() + 1),
                      status(2, x: 1047, y: 50), status(2, x: 800)] {
            XCTAssertNil(MenuAnchor(rows: [stale, own], iconID: suite.id, boundary: wall))
        }
        XCTAssertNil(MenuAnchor(rows: [own], iconID: suite.id, boundary: wall))
    }

    func testBothIconsOffUseOnlyTheExistingDividerEdge() throws {
        let wall = status(1, x: -1993, width: 3040, visible: false)
        let neighbor = status(4, x: 1047)
        let anchor = try XCTUnwrap(MenuAnchor(rows: [wall, neighbor], iconID: nil, boundary: wall))
        XCTAssertEqual(anchor.item.id, wall.id)
        XCTAssertFalse(anchor.left)
        XCTAssertEqual(anchor.reference.minX, wall.frame.maxX)
        let display = BarDisplay(frame: CGRect(x: 0, y: 0, width: 1520, height: 960),
                                 right: CGRect(x: 840, y: 923, width: 680, height: 37), desktopTop: 960)
        XCTAssertTrue(anchor.isOnDisplay(display, boundary: wall))
        XCTAssertTrue(display.canOpen(status(5, x: 1009).frame, beside: anchor.reference))
        XCTAssertFalse(display.canOpen(status(5, x: 810).frame, beside: anchor.reference))
        let other = BarDisplay(frame: CGRect(x: 1520, y: 0, width: 1920, height: 960), right: nil, desktopTop: 960)
        XCTAssertFalse(anchor.isOnDisplay(other, boundary: wall))
        XCTAssertNil(MenuAnchor(rows: [], iconID: nil, boundary: status(1, x: 900, pid: getpid() + 1)))
    }

    @MainActor func testNoIdleSlotAfterPauseOrClearingHiddenSelection() throws {
        let model = try fixture()
        model.setIconVisible(false, image: nil)
        XCTAssertNil(model.anchorItem)
        XCTAssertEqual(model.buttonID, 0)
        XCTAssertTrue(model.needsDivider)
        model.recover(.manual)
        XCTAssertFalse(model.needsDivider)
        model.resume()
        model.hidden = [:]
        XCTAssertFalse(model.needsDivider)
        model.busy = true
        XCTAssertTrue(model.needsDivider)
        model.busy = false
        model.setIconVisible(true, image: nil)
        XCTAssertFalse(model.needsDivider)
        model.setIconVisible(false, image: nil)
        model.recover(.layout)
        XCTAssertFalse(model.needsDivider)
    }

    @MainActor func testIconToggleDoesNotChangeHidingOrRecovery() throws {
        let model = try fixture()
        model.customLayout = true
        model.order.append(model.handleKey)
        let original = model.currentLayout
        let control = NSButton(frame:.zero)
        let icon = try XCTUnwrap(NSImage(systemSymbolName:"menubar.rectangle", accessibilityDescription:nil))
        model.configureIcon(control, image:icon)
        XCTAssertTrue(model.showsIcon)
        XCTAssertNotNil(control.image)
        model.setIconVisible(false, image:icon)
        model.configureIcon(control, image:icon)
        XCTAssertNil(control.image)
        XCTAssertFalse(control.isEnabled)
        XCTAssertFalse(control.isAccessibilityElement())
        XCTAssertNil(control.toolTip)
        XCTAssertFalse(model.showsIcon)
        XCTAssertEqual(model.currentLayout, original)
        XCTAssertTrue(model.folded)
        XCTAssertFalse(model.paused)
        model.recover(.manual)
        XCTAssertTrue(model.paused)
        XCTAssertFalse(model.showsIcon)
        model.setIconVisible(true, image:icon)
        model.configureIcon(control, image:icon)
        XCTAssertNotNil(control.image)
        XCTAssertTrue(control.isEnabled)
        XCTAssertTrue(control.isAccessibilityElement())
        XCTAssertTrue(model.showsIcon)
        XCTAssertTrue(model.paused)
        XCTAssertEqual(model.currentLayout, original)
    }

    @MainActor func testLaunchWakesBeforeNormalTickOnlyWhenSafe() async throws {
        let model = try fixture()
        var ready = false
        model.automaticInputReady = { ready }
        model.applySavedLayout()
        XCTAssertEqual(model.layoutDelay, .input)
        XCTAssertFalse(model.resumePendingLayout(manual:true))
        ready = true
        model.activeMenu = true
        XCTAssertFalse(model.resumePendingLayout())
        model.activeMenu = false
        model.busy = true
        XCTAssertFalse(model.resumePendingLayout())
        model.busy = false
        for _ in 0..<20 where model.layoutDelay != nil {
            try await Task.sleep(for:.milliseconds(50))
        }
        XCTAssertNil(model.layoutDelay)
        XCTAssertFalse(model.resumePendingLayout())
        XCTAssertTrue(model.folded)
    }

    @MainActor func testLaunchSkipsEmptyPausedAndUntrustedLayouts() throws {
        let model = try fixture()
        model.automaticInputReady = { false }
        model.pause = .manual
        model.applySavedLayout()
        XCTAssertNil(model.layoutDelay)
        model.pause = nil
        model.trusted = false
        model.applySavedLayout()
        XCTAssertNil(model.layoutDelay)
        model.trusted = true
        model.hidden = [:]
        model.applySavedLayout()
        XCTAssertNil(model.layoutDelay)
        model.customLayout = true
        model.applySavedLayout()
        XCTAssertEqual(model.layoutDelay, .input)
        model.recover(.manual)
        XCTAssertNil(model.layoutDelay)
        XCTAssertFalse(model.resumePendingLayout(manual:true))
    }

    @MainActor func testPendingLayoutRechecksPermissionAndPreservesChoices() throws {
        let model = try fixture()
        let original = model.currentLayout
        model.automaticInputReady = { false }
        model.applySavedLayout()
        model.readAccess = { false }
        model.automaticInputReady = { true }
        XCTAssertFalse(model.resumePendingLayout(manual:true))
        XCTAssertNil(model.layoutDelay)
        XCTAssertTrue(model.paused)
        XCTAssertEqual(model.currentLayout, original)
    }

    @MainActor func testWaitingLayoutFeedbackFitsInBothAppearances() throws {
        let model = try fixture()
        model.automaticInputReady = { false }
        model.applySavedLayout()
        defer { model.recover(.manual) }
        for dark in [false, true] {
            let panel = try ZenSnapshot.render(Dashboard(model: model, openSettings: {}), dark: dark)
            let layout = try ZenSnapshot.render(BarSettings(model: model), dark: dark)
            XCTAssertEqual(try XCTUnwrap(NSBitmapImageRep(data: panel)).pixelsWide, 652)
            XCTAssertEqual(try XCTUnwrap(NSBitmapImageRep(data: layout)).pixelsHigh, 1104)
            if let output = ProcessInfo.processInfo.environment["BARZEN_PREVIEW_OUTPUT"] {
                let path = URL(fileURLWithPath: output)
                let mode = dark ? "dark" : "light"
                try panel.write(to: path.appendingPathComponent("waiting-panel-\(mode).png"))
                try layout.write(to: path.appendingPathComponent("waiting-layout-\(mode).png"))
            }
        }
    }

    @MainActor func testFailureFeedbackFitsInBothAppearances() throws {
        let model = try fixture()
        model.rememberVerified(slots, visible: [4], ordered: true)
        model.hidden["d"] = "Unavailable Sample Application"
        model.failedOwners = [1: "a", 3: "b", 4: "c"]
        model.menuFailure = MenuFailure(owner: "a", window: 1, secondary: false, reason: "Not enough space")
        for dark in [false, true] {
            let panel = try ZenSnapshot.render(Dashboard(model: model, openSettings: {}), dark: dark)
            let layout = try ZenSnapshot.render(BarSettings(model: model), dark: dark)
            let panelImage = try XCTUnwrap(NSBitmapImageRep(data: panel))
            let layoutImage = try XCTUnwrap(NSBitmapImageRep(data: layout))
            XCTAssertEqual(panelImage.pixelsWide, 652)
            XCTAssertLessThan(panelImage.pixelsHigh, 1200)
            XCTAssertEqual(layoutImage.pixelsHigh, 1104)
            if let output = ProcessInfo.processInfo.environment["BARZEN_PREVIEW_OUTPUT"] {
                let path = URL(fileURLWithPath: output)
                let mode = dark ? "dark" : "light"
                try panel.write(to: path.appendingPathComponent("panel-\(mode).png"))
                try layout.write(to: path.appendingPathComponent("layout-\(mode).png"))
            }
        }
    }
}
