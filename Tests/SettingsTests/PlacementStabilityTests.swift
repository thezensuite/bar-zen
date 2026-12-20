import AppKit
import Policy
import XCTest
import ZenCompatibility
import ZenSystem
@testable import BarModule

final class PlacementStabilityTests: XCTestCase {
    private let missed = HiddenRetry.Candidate(id: 1, owner: "a", pid: 42,
        frame: CGRect(x: 120, y: 0, width: 20, height: 24),
        divider: CGRect(x: -900, y: 0, width: 1020, height: 24))

    func testInterruptedLaunchRecoversWithoutUnskippingSiblingOrReordering() {
        var retry = HiddenRetry()
        let slots = [Slot(2,"a",left:true), Slot(1,"a",left:false), Slot(3,"b",left:false)]
        var skipped: Set<UInt32> = [1,3]
        XCTAssertEqual(plan(effectiveSlots(slots, skipping:skipped), hiding:["a"]), .collapse)
        XCTAssertNil(retry.next([missed]))
        let id = retry.next([missed])
        XCTAssertEqual(id, 1)
        if let id { skipped.remove(id) }
        XCTAssertEqual(skipped, [3])
        XCTAssertEqual(plan(effectiveSlots(slots, skipping:skipped), hiding:["a"]), .move(1,left:true))
        retry.reconcile([:])
        XCTAssertNil(retry.next([missed]))
        XCTAssertEqual(retry.next([missed]), 1)
    }

    func testFailedRetryStopsAndKeepsManualRetryAvailable() {
        var retry = HiddenRetry()
        XCTAssertNil(retry.next([missed]))
        XCTAssertEqual(retry.next([missed]), 1)
        for _ in 0..<30 {
            retry.reconcile([1:"a"])
            XCTAssertNil(retry.next([missed]))
        }
        retry.reconcile([1:"different"])
        XCTAssertNil(retry.next([missed]))
        XCTAssertEqual(retry.next([missed]), 1)
    }

    func testUnstableWindowOrInterveningInputNeedsNewConfirmation() {
        var retry = HiddenRetry()
        for change in [
            HiddenRetry.Candidate(id: 1, owner:"b", pid:42, frame:missed.frame, divider:missed.divider),
            HiddenRetry.Candidate(id: 1, owner:"a", pid:43, frame:missed.frame, divider:missed.divider),
            HiddenRetry.Candidate(id: 1, owner:"a", pid:42, frame:missed.frame.offsetBy(dx:1,dy:0), divider:missed.divider),
            HiddenRetry.Candidate(id: 1, owner:"a", pid:42, frame:missed.frame, divider:missed.divider.offsetBy(dx:1,dy:0))
        ] {
            XCTAssertNil(retry.next([missed]))
            XCTAssertNil(retry.next([change]))
        }
        XCTAssertNil(retry.next([missed]))
        XCTAssertNil(retry.next([]))
        XCTAssertNil(retry.next([missed]))
        XCTAssertEqual(retry.next([missed]), 1)
    }

    @MainActor func testUpdateRequiresSettledFoldAndOrdinaryQuitStillRestores() {
        let services = ZenServices(previewLogin:.off, trusted:true, updates:.automatic)
        let model = Manager(preview:services, os:ZenOSVersion(15))
        model.folded = true
        XCTAssertFalse(model.canKeepGroupOnExit(restarting:false))
        XCTAssertTrue(model.canKeepGroupOnExit(restarting:true))
        model.busy = true
        XCTAssertFalse(model.canKeepGroupOnExit(restarting:true))
        model.busy = false
        model.activeMenu = true
        XCTAssertFalse(model.canKeepGroupOnExit(restarting:true))
        model.activeMenu = false
        model.failedOwners = [1:"a"]
        XCTAssertFalse(model.canKeepGroupOnExit(restarting:true))
        model.failedOwners = [:]
        model.paused = true
        XCTAssertFalse(model.canKeepGroupOnExit(restarting:true))
        model.paused = false
        model.trusted = false
        XCTAssertFalse(model.canKeepGroupOnExit(restarting:true))
    }

    func testStaleDividerCannotHideUnknownOrVisibleNeighborsOnUpdate() {
        let state = SavedLayout(hidden:["a":"First"], order:["a","b"], custom:true)
        let group = [Slot(1,"a",left:true),Slot(2,"b",left:false)]
        XCTAssertTrue(state.acceptsUpdateBoundary(group))
        XCTAssertFalse(state.acceptsUpdateBoundary(group + [Slot(3,nil,left:true)]))
        XCTAssertFalse(state.acceptsUpdateBoundary(group + [Slot(3,"b",left:true)]))
        XCTAssertFalse(state.matches(group, visible:[1,2], folded:true))
        XCTAssertTrue(state.matches(group, visible:[2], folded:true))
    }

    func testAutomaticPlacementWaitsLongerThanAnExplicitMenuRequest() {
        XCTAssertTrue(canStartDrag(buttonsDown:false, modifiersDown:false, idle:0.3))
        XCTAssertFalse(canStartDrag(buttonsDown:false, modifiersDown:false, idle:0.79, automatic:true))
        XCTAssertTrue(canStartDrag(buttonsDown:false, modifiersDown:false, idle:0.8, automatic:true))
        XCTAssertFalse(canStartDrag(buttonsDown:true, modifiersDown:false, idle:5, automatic:true))
        XCTAssertFalse(canStartDrag(buttonsDown:false, modifiersDown:true, idle:5, automatic:true))
    }

    func testOrdinaryInputAllowsShortBreaksButNeverOverridesGestureSafety() {
        func ready(_ quiet: Double, gestures: Double = 1, button: Bool = false,
                   modifier: Bool = false, automatic: Bool = true) -> Bool {
            canStartDrag(buttonsDown:button, modifiersDown:modifier, idle:gestures,
                         automatic:automatic, motionAndTypingIdle:quiet)
        }
        XCTAssertFalse(ready(0.19))
        XCTAssertTrue(ready(0.2))
        XCTAssertTrue(ready(0.3))
        XCTAssertFalse(ready(0.5, gestures:0.79))
        XCTAssertFalse(ready(1, button:true))
        XCTAssertFalse(ready(1, modifier:true))
        XCTAssertFalse(ready(0.1, automatic:false))
        XCTAssertTrue(ready(0.2, gestures:0.2, automatic:false))
    }

    private func markers() throws -> (DragRelay.Marker, DragRelay.Marker) {
        let source = try XCTUnwrap(CGEventSource(stateID: .privateState))
        func marker(_ type: CGEventType) throws -> DragRelay.Marker {
            let event = try XCTUnwrap(CGEvent(mouseEventSource: source, mouseType: type,
                                              mouseCursorPosition: CGPoint(x: 900, y: 18), mouseButton: .left))
            return try XCTUnwrap(DragRelay.Marker(event, source: source))
        }
        return try (marker(.leftMouseDown), marker(.leftMouseUp))
    }

    func testOnlyOwnNullMarkerCanForwardOneMouseEvent() throws {
        let (press, release) = try markers()
        XCTAssertEqual(press.signal.type, .null)
        XCTAssertEqual(release.signal.type, .null)
        let relay = DragRelay()
        relay.pending = press
        let other = try XCTUnwrap(press.signal.copy())
        other.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()) + 1)
        XCTAssertNil(relay.take(marker: other))
        press.mouse.setIntegerValueField(.eventSourceUserData, value: press.tag)
        XCTAssertNil(relay.take(marker: press.mouse))
        XCTAssertNil(relay.take(marker: release.signal))
        XCTAssertTrue(relay.take(marker: press.signal) === press.mouse)
        XCTAssertNil(relay.take(marker: press.signal))
        relay.pending = release
        XCTAssertNil(relay.take(marker: press.signal))
        XCTAssertTrue(relay.take(marker: release.signal) === release.mouse)
    }

    func testMissingPressMarkerDoesNotStartADrag() throws {
        let (press, release) = try markers()
        XCTAssertFalse(DragRelay.deliver(press, release, forward: { marker in
            XCTAssertEqual(marker.mouse.type, .leftMouseDown)
            return false
        }, owner: { _ in XCTFail("No owner event without a matching press") }))
    }

    func testReleaseIsBoundedAndOwnerIsAlwaysBalanced() throws {
        let (press, release) = try markers()
        for failures in 0...2 {
            var forwarded = [CGEventType]()
            var owner = [CGEventType]()
            XCTAssertTrue(DragRelay.deliver(press, release, forward: { marker in
                let type = marker.mouse.type
                forwarded.append(type)
                if type == .leftMouseDown { return true }
                XCTAssertEqual(owner, [.leftMouseDown])
                return forwarded.count > failures + 1
            }, owner: { owner.append($0.mouse.type) }))
            XCTAssertEqual(forwarded, failures == 0 ? [.leftMouseDown, .leftMouseUp] :
                                                      [.leftMouseDown, .leftMouseUp, .leftMouseUp])
            XCTAssertEqual(owner, [.leftMouseDown, .leftMouseUp])
        }
    }
}
