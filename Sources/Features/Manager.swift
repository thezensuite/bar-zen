import ZenCompatibility
import AppKit
import ZenSystem
import Policy

struct Tile: Identifiable {
    let id: String
    let name: String
    let icon: NSImage
    let keys: [CGWindowID]
    var system: Bool { id.hasPrefix("com.apple.menuextra.") }
    var running: Bool { !keys.isEmpty }
}

enum Scale: Int, CaseIterable {
    case small = 28, medium = 38, large = 50
    var label: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        }
    }
}

@MainActor
final class Manager: ObservableObject {
    let services: ZenServices
    let defaults: UserDefaults
    lazy var button = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    lazy var divider = NSStatusBar.system.statusItem(withLength: 1)
    @Published var tiles = [Tile]()
    @Published var hidden: [String:String]
    enum Pause {
        case manual, unavailable, layout, safeMode, shutdown

        static func saved(in defaults: UserDefaults) -> Self? {
            defaults.bool(forKey: "manualPause") ? .manual : nil
        }
    }
    @Published var pause: Pause?
    var paused: Bool { pause != nil }
    @Published var busy = false
    @Published var message: String?
    @Published var trusted: Bool
    @Published var editing = false
    @Published var size: Scale {
        didSet { defaults.set(size.rawValue, forKey: "size") }
    }
    var folded = false
    @Published var activeMenu = false
    @Published var verifiedLayout: SavedLayout?
    @Published var menuFailure: MenuFailure?
    var showFailure: () -> Void = {}
    var retryShortcut: () -> Void = {}
    var readAccess: () -> Bool = { ZenPermissions.live.isTrusted }
    var generation = 0
    var order: [String]
    let handleKey = "barzen:handle"
    var customLayout = false
    @Published var failedOwners = [UInt32: String]()
    var skipped: Set<UInt32> { Set(failedOwners.keys) }
    enum LayoutDelay {
        case input, placement
    }
    @Published private(set) var layoutDelay: LayoutDelay?
    private var deferredLayout: Bool { layoutDelay != nil }
    private var inputWakeup: Task<Void, Never>?
    var automaticInputReady: () -> Bool = { dragInputIsIdle(automatic:true) }
    private var retryAfter: TimeInterval?
    private var hiddenRetry = HiddenRetry()
    private var resumingGroup = false
    private var layoutRecovery = LayoutRecovery()
    private var startup = StartupRestore()
    private var shuttingDown = false
    private var arrivals = ArrivalCheck()
    var closePanel: () -> Void = {}
    // Only restore items moved by BarZen. Window IDs are transient across launches.
    struct Origin: Codable {
        let owner: String
        let window: UInt32
        let next: UInt32?
        var nextOwner: String?

        // Window IDs can change or be reused after a display or app restart.
        func neighbor(in candidates: [Slot]) -> UInt32? {
            guard let next else { return nil }
            if candidates.contains(where: { $0.id == next && (nextOwner == nil || $0.owner == nextOwner) }) {
                return next
            }
            guard let nextOwner else { return nil }
            let matches = candidates.filter { $0.owner == nextOwner }
            return matches.count == 1 ? matches[0].id : nil
        }
    }
    var origins: [Origin] = [] {
        didSet { defaults.set(try? JSONEncoder().encode(origins),forKey:"origins") }
    }
    var lastExtras = [UInt32:String]()
    var lastIDs = Set<UInt32>()
    private(set) var absentAtLaunch: Set<String>?

    // A dormant preference can survive an upgrade for months. Once the app
    // appears, a later disappearance must block verification for this session.
    func observeOwners(_ owners: Set<String>) {
        guard canManage, !owners.isEmpty else { return }
        if absentAtLaunch == nil {
            let saved = Set(hidden.keys).union(order).subtracting([handleKey])
            absentAtLaunch = saved.filter { key in
                guard let verifiedLayout else { return true }
                return verifiedLayout.hidden[key] == hidden[key] &&
                    (verifiedLayout.order.contains(key) || verifiedLayout.hidden[key] != nil)
            }
        }
        absentAtLaunch?.subtract(owners)
    }
    @Published var emergencyAvailable = true
    private(set) var showsIcon = true

    private weak var suiteItem: NSStatusItem?
    private var embedded = false
    var anchorItem: NSStatusItem? { showsIcon ? button : suiteItem }

    // AppKit pads even a one-point status item. Remove the entire slot.
    // The Suite owns its item and can replace it independently of our icon.
    func setIconVisible(_ visible: Bool, image: NSImage?, suite: NSStatusItem? = nil) {
        let changed = !embedded || showsIcon != visible || suiteItem !== suite
        embedded = true
        suiteItem = suite
        showsIcon = visible
        guard changed, !services.isPreview else { return }
        button.isVisible = visible
        if let control = button.button { configureIcon(control, image: image) }
        refresh()
    }

    var needsDivider: Bool { !embedded || folded || busy }

    private func syncDivider() {
        guard supported, !services.isPreview, divider.isVisible != needsDivider else { return }
        divider.isVisible = needsDivider
        divider.button?.isEnabled = false
    }

    private func anchor(_ rows: [Item], at boundary: Item) -> MenuAnchor? {
        let id = anchorItem.map { UInt32(clamping: $0.button?.window?.windowNumber ?? 0) }
        guard let anchor = MenuAnchor(rows: rows, iconID: id, boundary: boundary) else { return nil }
        // Before folding, the expanded group can push the divider offscreen.
        guard folded else { return anchor }
        guard let top = NSScreen.screens.first?.frame.maxY,
              NSScreen.screens.contains(where: { screen in
                  let display = BarDisplay(frame: screen.frame, right: screen.auxiliaryTopRightArea, desktopTop: top)
                  return anchor.isOnDisplay(display, boundary: boundary)
              }) else { return nil }
        return anchor
    }

    func configureIcon(_ control: NSButton, image: NSImage?) {
        control.highlight(false)
        control.image = showsIcon ? image : nil
        control.isEnabled = showsIcon
        control.setAccessibilityElement(showsIcon)
        control.toolTip = showsIcon ? (message ?? "BarZen") : nil
    }

    var buttonID: UInt32 { showsIcon ? UInt32(clamping: button.button?.window?.windowNumber ?? 0) : 0 }
    var dividerID: UInt32 { divider.isVisible ? UInt32(clamping: divider.button?.window?.windowNumber ?? 0) : 0 }
    private let os: ZenOSVersion
    var menuAccess: ZenCapability {
        ZenCapability.evaluate(on: os, supportedMajors: [15, 26], requiresAccessibility: true, trusted: trusted)
    }
    var supported: Bool { menuAccess != .unsupportedSystem }
    var showsHidingControls: Bool { supported && (paused || !hidden.isEmpty || customLayout) }
    var canManage: Bool { menuAccess == .available && emergencyAvailable }

    init(preview: ZenServices? = nil, os: ZenOSVersion = .current,
         services live: ZenServices? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.os = os
        let services = preview ?? live ?? ZenServices()
        self.services = services
        trusted = services.trusted
        if let preview {
            readAccess = { preview.trusted }
            hidden = [:]
            order = []
            size = .medium
            return
        }
        verifiedLayout = SavedLayout.load(defaults)
        customLayout = defaults.bool(forKey:"customLayout")
        if let data = defaults.data(forKey:"origins") {
            origins = (try? JSONDecoder().decode([Origin].self,from:data)) ?? []
        }
        hidden = defaults.dictionary(forKey:"hidden") as? [String:String] ?? [:]
        pause = Pause.saved(in: defaults)
        order = defaults.stringArray(forKey:"order") ?? []
        size = Scale(rawValue: defaults.integer(forKey:"size")) ?? .medium
        guard supported else { return }
        // AppKit saves the divider's last folded position. On a fresh launch
        // it may put unrelated items on the hidden side before the first scan.
        // Keep the user's button position, reset only the internal divider.
        // A clean Sparkle restart can reuse the last verified group once.
        let restart = defaults.double(forKey:"updateBoundary")
        defaults.removeObject(forKey:"updateBoundary")
        resumingGroup = restart > 0 && !paused && trusted && !defaults.bool(forKey:"unclean")
        if resumingGroup {
            UserDefaults.standard.set(restart, forKey:"NSStatusItem Preferred Position Boundary")
        } else {
            UserDefaults.standard.removeObject(forKey:"NSStatusItem Preferred Position Boundary")
        }
        UserDefaults.standard.register(defaults: ["NSStatusItem Preferred Position BarZen": 240,
                                     "NSStatusItem Preferred Position Boundary": 10000])
        button.autosaveName = "BarZen"
        button.isVisible = true
        divider.autosaveName = "Boundary"
        divider.isVisible = true
        divider.button?.isEnabled = false
    }

    func prepareForLaunch() {
        guard supported else { return }
        // Legacy "paused" also recorded lost permissions and failed scans.
        // Mirror only explicit intent for older builds, never infer it from that bit.
        if defaults.bool(forKey: "paused") && pause != .manual {
            defaults.set(false, forKey: "paused")
        }
        let enabled = pause != .manual && (!hidden.isEmpty || customLayout)
        if !startup.prepare(defaults, enabled: enabled) {
            pause = .safeMode
            resumingGroup = false
            message = "Safe mode: layout restore was interrupted twice. Choose Resume Hiding to retry."
        }
        // Older builds and the one-shot update boundary still use this flag.
        defaults.set(true, forKey: "unclean")
        defaults.synchronize()
    }

    private var pending: [UUID: Task<Void, Never>] = [:]

    private func schedule(_ operation: @escaping @MainActor () async -> Void) {
        let key = UUID()
        pending[key] = Task { [weak self] in
            await operation()
            self?.pending[key] = nil
        }
    }

    /// Let an in-flight drag finish before recovering the original positions.
    /// Keep the divider alive until all asynchronous work has completed.
    func shutdown(restarting: Bool = false) async {
        shuttingDown = true
        startup.end(defaults)
        let keepGroup = canKeepGroupOnExit(restarting:restarting)
        clearLayoutDelay()
        generation += 1
        for job in Array(pending.values) { await job.value }
        if supported {
            if keepGroup && preserveGroupForUpdate() {
                // Removing the divider reveals the group. Keep the original
                // neighbors for a later pause or ordinary quit.
                let position = UserDefaults.standard.double(forKey:"NSStatusItem Preferred Position Boundary")
                defaults.set(position, forKey:"updateBoundary")
            } else if !origins.isEmpty && ZenPermissions.live.isTrusted {
                await withCheckedContinuation { continuation in
                    recover(.shutdown) { continuation.resume() }
                }
            }
            expand()
            defaults.set(false, forKey: "unclean")
            defaults.synchronize()
            NSStatusBar.system.removeStatusItem(divider)
        }
        NSStatusBar.system.removeStatusItem(button)
    }

    func canKeepGroupOnExit(restarting: Bool) -> Bool {
        restarting && folded && !paused && canManage && failedOwners.isEmpty &&
        !busy && !activeMenu && !deferredLayout && retryAfter == nil
    }

    private func preserveGroupForUpdate() -> Bool {
        guard readAccess() else { return false }
        let rows = Item.bar()
        guard let wall = rows.first(where: { $0.id == dividerID }),
              anchor(rows, at: wall) != nil else { return false }
        let slots = placementRows(rows, boundary:wall).map {
            Slot($0.id, $0.key, left:$0.frame.midX < wall.frame.minX)
        }
        return ordering(rows) == nil && slots.contains(where: \.left) &&
            currentLayout.matches(slots, visible:Set(rows.filter(\.visible).map(\.id)),
                                  folded:folded, dormant:absentAtLaunch ?? [])
    }

    // Focus changes, timer ticks and user actions must observe the same transition.
    // In particular a refresh must never consume a revocation before tick sees it.
    @discardableResult
    func checkAccess() -> Bool {
        guard supported else { return false }
        let access = readAccess()
        let changed = trusted != access
        if changed { trusted = access }
        if !access && !shuttingDown && (!hidden.isEmpty || customLayout || busy || folded) {
            if pause == nil || pause == .layout {
                recover(.unavailable)
            } else if busy {
                // Losing access while expanding on a manual pause cancels
                // the pending moves without changing the user's choice.
                generation += 1
                busy = false
                syncDivider()
            }
        } else if changed && access && !paused {
            delayLayout(.input)
        }
        return access
    }

    func setShortcutAvailable(_ available: Bool) {
        if emergencyAvailable != available { emergencyAvailable = available }
        if !available && (pause == nil || pause == .layout) { recover(.unavailable) }
    }

    func refresh() {
        guard supported else { return }
        checkAccess()
        guard !services.isPreview else { return }
        let rows = Item.bar()
        reconcileFailures(rows)
        let items = rows.filter { $0.key != nil }
        if let failure = menuFailure, !items.contains(where: { $0.id == failure.window && $0.key == failure.owner }) {
            menuFailure = nil
        }
        let groups = Dictionary(grouping:items) { $0.key! }
        observeOwners(Set(groups.keys))
        let dormant = BundleMigration.dormantAliases(hidden: hidden, live: Set(groups.keys))
        var ids = Set(groups.keys).union(hidden.keys).subtracting(dormant.keys)
        if showsIcon { ids.insert(handleKey) }
        let live = rows.compactMap { $0.id == buttonID ? handleKey : $0.key }
        // Keep hidden tiles independent of the order macOS happens to move them.
        let saved = customLayout ? order : order.filter { hidden[$0] != nil }
        let current = mergedOrder(saved,live:live + ids.sorted()).filter(ids.contains)
        if !customLayout && order.isEmpty && !hidden.isEmpty {
            order = current.filter { hidden[$0] != nil }
            defaults.set(order,forKey:"order")
        }
        tiles = current.map { key in
            if key == handleKey {
                return Tile(id:key,name:"BarZen",icon:NSApp.applicationIconImage,keys:[buttonID])
            }
            let group = groups[key] ?? []
            let icon: NSImage?
            if key.hasPrefix("com.apple.menuextra.") {
                icon = SystemExtra.image(for:key)
            } else {
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:key)
                icon = group.first?.app?.icon ?? url.map { NSWorkspace.shared.icon(forFile:$0.path) }
            }
            return Tile(id:key, name:group.first?.name ?? hidden[key] ?? key,
                        icon:icon ?? NSWorkspace.shared.icon(for:.applicationBundle),
                        keys:group.map(\.id))
        }
        if !deferredLayout, retryAfter == nil, !busy, !paused, canManage,
           currentLayout != verifiedLayout {
            let visible = Set(rows.filter(\.visible).map(\.id))
            if let wall = rows.first(where: { $0.id == dividerID }), anchor(rows, at: wall) != nil {
                let slots = placementRows(rows, boundary: wall).map {
                    Slot($0.id, $0.key, left: $0.frame.midX < wall.frame.minX)
                }
                rememberVerified(slots, visible: visible, ordered: ordering(rows) == nil)
            } else if !divider.isVisible && hidden.isEmpty && !folded {
                rememberVerified(rows.map { Slot($0.id, $0.key, left: false) },
                                 visible: visible, ordered: ordering(rows) == nil)
            }
        }
        verifyChange(rows)
        syncDivider()
    }

    private func clearFailures() {
        failedOwners.removeAll()
        hiddenRetry = HiddenRetry()
    }

    private func skip(_ item: Item) {
        guard let key = item.key else { return }
        failedOwners[item.id] = key
    }

    private func reconcileFailures(_ rows: [Item]) {
        guard !failedOwners.isEmpty else { return }
        let wall = folded ? rows.first { $0.id == dividerID } : nil
        let remaining = failedOwners.filter { id, owner in
            guard let row = rows.first(where: { $0.id == id && $0.key == owner }) else { return false }
            // An offscreen icon on the wrong side may just be clipped by the notch.
            guard let wall, hidden[owner] != nil, !row.visible,
                  abs(row.point.y - wall.point.y) < 5 else { return true }
            return row.frame.maxX > wall.frame.minX
        }
        if remaining != failedOwners { failedOwners = remaining }
    }

    func retry(_ tile: Tile) {
        guard checkAccess(), canManage, !paused, !busy, !activeMenu,
              let current = tiles.first(where: { $0.id == tile.id }),
              current.keys.contains(where: { failedOwners[$0] == current.id }) else { return }
        failedOwners = failedOwners.filter { $0.value != current.id }
        apply(keepFolded: true)
    }

    func restoreVerified() {
        guard checkAccess(), canManage, !busy, !activeMenu, canRestore, let verifiedLayout else { return }
        hidden = verifiedLayout.hidden
        order = verifiedLayout.order
        customLayout = verifiedLayout.custom
        defaults.set(hidden, forKey: "hidden")
        defaults.set(order, forKey: "order")
        defaults.set(customLayout, forKey: "customLayout")
        menuFailure = nil
        clearFailures()
        message = nil
        if paused { refresh() } else { apply() }
    }

    // Hidden edits must not append newly launched visible apps to a custom
    // order. That would drag them to the end on the next reconciliation.
    private var hiddenOrder: [String] {
        mergedOrder(order, live: tiles.filter { hidden[$0.id] != nil }.map(\.id))
    }

    func reorder(_ source: String, _ target: String) {
        guard checkAccess(), canManage, !busy, !activeMenu,
              hidden[source] != nil, hidden[target] != nil,
              tiles.contains(where: { $0.id == source }) else { return }
        order = reordered(hiddenOrder, moving:source, onto:target)
        defaults.set(order, forKey:"order")
        refresh()
    }

    func placeTile(_ tile:Tile, hidden hide:Bool, onto target:String?) {
        guard checkAccess(), !busy, !activeMenu, canManage, !(tile.id == handleKey && hide),
              let current = tiles.first(where: { $0.id == tile.id }) else { return }
        if !current.running && !hide { toggle(current); return }
        let wasHidden = hidden[tile.id] != nil
        if wasHidden == hide && tile.id == target { return }
        let ids = hide ? mergedOrder(hiddenOrder, live: [tile.id])
                       : mergedOrder(customLayout ? order : [], live: tiles.map(\.id))
        order = placedOrder(ids,moving:tile.id,onto:target)
        defaults.set(order,forKey:"order")
        if !hide { customLayout = true; defaults.set(true,forKey:"customLayout") }
        setHidden(tile, hide)
        refresh()
        if menuFailure?.owner == tile.id { menuFailure = nil }
        guard !paused else { return }
        if hide {
            // Reordering hidden tiles only changes the panel. New selections
            // use the same folded reconciliation as an arriving status item.
            guard !wasHidden else { return }
            failedOwners = failedOwners.filter { $0.value != tile.id }
            applySavedLayout()
            return
        }
        guard !services.isPreview else { return }
        if !wasHidden {
            // A visible-only sort does not need to flash the hidden icons.
            busy = true
            failedOwners = failedOwners.filter { $0.value != tile.id }
            message = nil
            let token = generation
            schedule { [self] in
                await sortVisible(token)
                if token == generation { busy = false; refresh() }
            }
        } else { apply() }
    }

    func screenChanged() {
        guard checkAccess(), canManage, !paused else { return }
        clearLayoutDelay()
        generation += 1
        let token = generation
        busy = true
        activeMenu = false
        startup.end(defaults, retry: true)
        // Wait for the display and status windows to settle after wake/hotplug.
        schedule { [self] in
            try? await Task.sleep(for:.milliseconds(1400))
            guard token == generation else { return }
            busy = false
            refresh()
            guard token == generation else { return }
            clearFailures()
            arrivals = ArrivalCheck()
            apply(keepFolded:true)
        }
    }

    func ordering(_ rows:[Item]) -> LayoutMove? {
        guard customLayout else { return nil }
        let visible = rows.filter { item in
            if item.id == buttonID { return showsIcon }
            guard let key = item.key else { return false }
            return hidden[key] == nil && failedOwners[item.id] == nil
        }
        let desired = order.flatMap { key in
            visible.filter { ($0.id == buttonID ? handleKey : $0.key) == key }.map(\.id)
        }
        return nextMove(visible.map(\.id),desired:desired,handle:buttonID)
    }

    // Yield instead of rescanning the entire bar while the user is working.
    // The regular timer can start a fresh pass after a long gesture.
    private func waitForInput(_ token: Int) async -> Bool {
        for _ in 0..<12 {
            guard token == generation, checkAccess() else { return false }
            if dragInputIsIdle(automatic:!activeMenu) { return true }
            try? await Task.sleep(for:.milliseconds(100))
        }
        if token == generation && !paused { delayLayout(.input) }
        return false
    }

    private func sortVisible(_ token:Int) async {
        var tried = Set<String>()
        while customLayout && generation == token {
            guard await waitForInput(token) else { return }
            let rows = Item.bar()
            guard let move = ordering(rows),
                  let source = rows.first(where:{$0.id == move.source}),
                  let target = rows.first(where:{$0.id == move.target}) else { return }
            let pair = "\(move.source):\(move.target)"
            if !tried.insert(pair).inserted || tried.count > rows.count * 3 {
                skip(source)
                continue
            }
            if await drag(source,beside:target,left:move.left) {
                try? await Task.sleep(for:.milliseconds(260))
            } else {
                guard generation == token, checkAccess() else { return }
                if !dragInputIsIdle(automatic:true) { delayLayout(.input); return }
                skip(source)
            }
        }
    }

    private struct VisibilityChange {
        let owner: String
        let window: UInt32
        let hide: Bool
        let generation: Int
        let deadline: TimeInterval
    }
    private var requestedChange: VisibilityChange?

    private func verifyChange(_ rows: [Item]) {
        guard let change = requestedChange else { return }
        guard change.generation == generation, !paused, canManage,
              ProcessInfo.processInfo.systemUptime < change.deadline else {
            requestedChange = nil
            return
        }
        guard !busy, !activeMenu, !deferredLayout, retryAfter == nil,
              currentLayout == verifiedLayout else { return }
        requestedChange = nil
        guard failedOwners[change.window] == nil, (hidden[change.owner] != nil) == change.hide,
              let item = rows.first(where: { $0.id == change.window && $0.key == change.owner }) else { return }
        SuiteAction.completed(item.visible != change.hide)
    }

    private func setHidden(_ tile: Tile, _ hide: Bool) {
        requestedChange = nil
        // Only an explicit edit starts verification. Never infer intent from reconciliation.
        if !paused, !services.isPreview, (hidden[tile.id] != nil) != hide, SuiteAction.requested,
           let row = Item.bar().first(where: { $0.key == tile.id && tile.keys.contains($0.id) && $0.visible == hide }) {
            requestedChange = VisibilityChange(owner: tile.id, window: row.id, hide: hide,
                generation: generation, deadline: ProcessInfo.processInfo.systemUptime + 20)
        }
        let live = Set(tiles.filter(\.running).map(\.id))
        let dormant = BundleMigration.dormantAliases(hidden: hidden, live: live)
        for (alias, owner) in dormant where owner == tile.id && hidden[alias] != nil {
            hidden[alias] = hide ? tile.name : nil
        }
        hidden[tile.id] = hide ? tile.name : nil
        defaults.set(hidden, forKey: "hidden")
    }

    func toggle(_ tile: Tile) {
        guard checkAccess(), canManage, !busy, !activeMenu, hidden[tile.id] != nil else { return }
        setHidden(tile, false)
        if menuFailure?.owner == tile.id { menuFailure = nil }
        failedOwners = failedOwners.filter { $0.value != tile.id }
        if paused { refresh() } else { apply() }
    }

    func permissions() {
        guard supported else { return }
        closePanel()
        if !services.isPreview { ZenAccessibility.openSettings() }
    }

    private func resetDivider() {
        NSStatusBar.system.removeStatusItem(divider)
        UserDefaults.standard.set(10000,forKey:"NSStatusItem Preferred Position Boundary")
        divider = NSStatusBar.system.statusItem(withLength:1)
        divider.autosaveName = "Boundary"
        divider.isVisible = true
        divider.button?.isEnabled = false
        folded = false
    }

    func expand() {
        guard supported else { return }
        if !services.isPreview { divider.length = 1 }
        folded = false
    }

    private func restore(_ item:Item, in all:[Item], fallback:MenuAnchor) async {
        let previous = origins.last { $0.owner == item.key && $0.window == item.id }
        let candidates = all.filter {
            $0.id != item.id && $0.id != dividerID && $0.reachable(beside: fallback)
        }
        let anchor = previous?.neighbor(in: candidates.map { Slot($0.id, $0.key, left: false) })
        let neighbor = candidates.first { $0.id == anchor }
        let destination = neighbor.map(MenuAnchor.init(icon:)) ?? fallback
        guard item.id != destination.item.id else { return }
        if await drag(item,beside:destination.item,left:destination.left) {
            try? await Task.sleep(for:.milliseconds(175))
        }
    }

    func recover(_ cause: Pause, _ reason: String? = nil, finished: (() -> Void)? = nil) {
        guard supported else { finished?(); return }
        if cause == .layout || cause == .unavailable {
            guard !shuttingDown, pause != .manual, pause != .safeMode else { finished?(); return }
        }
        if cause == .layout { layoutRecovery.interrupted() }
        else { layoutRecovery = LayoutRecovery() }
        clearLayoutDelay()
        generation += 1
        retryAfter = nil
        pause = cause
        startup.end(defaults, retry: layoutRecovery.waiting || cause == .unavailable)
        if cause == .manual {
            defaults.set(true, forKey: "manualPause")
            defaults.set(true, forKey: "paused")
        }
        activeMenu = false
        busy = false
        expand()
        message = reason
        menuFailure = nil
        clearFailures()
        guard !services.isPreview else { finished?(); return }
        if showsIcon { button.button?.toolTip = reason ?? "BarZen · Hiding paused" }
        guard !origins.isEmpty, canManage, readAccess() else { syncDivider(); finished?(); return }
        busy = true
        syncDivider()
        let token = generation
        schedule { [self] in
            defer { finished?() }
            try? await Task.sleep(for:.milliseconds(320))
            for entry in origins.reversed() {
                guard await waitForInput(token) else { break }
                let all = Item.bar()
                guard let wall = all.first(where: { $0.id == dividerID }),
                      let handle = anchor(all, at: wall),
                      let item = all.first(where:{ $0.key == entry.owner && $0.id == entry.window }) else { continue }
                await restore(item,in:all,fallback:handle)
            }
            guard token == generation, checkAccess() else { return }
            let now = Item.bar()
            origins.removeAll { saved in
                !now.contains { $0.id == saved.window && $0.key == saved.owner && !$0.visible }
            }
            if !origins.isEmpty && reason == nil { message = "Some icons do not fit in the menu bar." }
            busy = false
            refresh()
        }
    }

    func resume() {
        guard checkAccess(), canManage, !busy, !activeMenu else { return }
        defaults.removeObject(forKey: "manualPause")
        defaults.set(false, forKey: "paused")
        startup.resume(defaults)
        layoutRecovery = LayoutRecovery()
        arrivals = ArrivalCheck()
        beginHiding()
    }

    private func beginHiding() {
        pause = nil
        apply(resuming: true)
    }

    func applySavedLayout() {
        guard canManage, !paused, !hidden.isEmpty || customLayout else { return }
        if automaticInputReady() { apply(keepFolded:true) }
        else { delayLayout(.input) }
    }

    private func clearLayoutDelay() {
        inputWakeup?.cancel()
        inputWakeup = nil
        if layoutDelay != nil { layoutDelay = nil }
    }

    private func delayAfterMiss() {
        // A changed window or an unavailable relay needs the normal backoff.
        delayLayout(automaticInputReady() ? .placement : .input)
    }

    private func delayLayout(_ reason: LayoutDelay) {
        clearLayoutDelay()
        layoutDelay = reason
        guard reason == .input else { return }
        // Sample only input, never the window inventory. Fall back to the
        // existing two-second tick during prolonged activity.
        inputWakeup = Task { [weak self] in
            for _ in 0..<50 {
                do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
                guard !Task.isCancelled, let self else { return }
                if self.resumePendingLayout() { return }
            }
        }
    }

    @discardableResult
    func resumePendingLayout(manual: Bool = false) -> Bool {
        guard deferredLayout, !busy, !activeMenu, !paused, canManage, retryAfter == nil else { return false }
        guard automaticInputReady() else {
            if manual { delayLayout(.input) }
            return false
        }
        guard checkAccess() else { return false }
        apply(keepFolded:true)
        return true
    }

    static func detachedRecoverySlots(_ rows: [Item]) -> [Slot]? {
        let managed = rows.filter { $0.key != nil }
        guard !managed.isEmpty, rows.contains(where: \.visible) else { return nil }
        return managed.map { Slot($0.id, $0.key, left: false) }
    }

    func tick() {
        guard supported else { return }
        let previous = trusted
        checkAccess()
        if previous != trusted { refresh() }
        if pause == .unavailable && canManage && !busy && !activeMenu && !shuttingDown {
            pause = nil
            applySavedLayout()
            return
        }
        guard !services.isPreview, !busy, !activeMenu else { hiddenRetry.next([]); return }
        if !paused && canManage {
            guard automaticInputReady() else { hiddenRetry.next([]); return }
            if let deadline = retryAfter, ProcessInfo.processInfo.systemUptime < deadline { return }
            if deferredLayout || retryAfter != nil {
                apply(keepFolded:true)
                return
            }
        }
        if hidden.isEmpty && !customLayout && !editing { return }
        let rows = Item.bar()
        let ids = Set(rows.map(\.id))
        // A module can be enabled while its existing Quartz window is idle.
        let extras = rows.reduce(into:[UInt32:String]()) { result,item in
            if let extra = item.extra { result[item.id] = extra.key }
        }
        let membershipChanged = ids != lastIDs || extras != lastExtras
        reconcileFailures(rows)
        hiddenRetry.reconcile(failedOwners)
        if membershipChanged {
            lastExtras = extras
            lastIDs = ids
            refresh()
        }
        if pause == .layout && layoutRecovery.waiting {
            var slots: [Slot]?
            var repairable = Set<UInt32>()
            let idle = canManage && dragInputIsIdle(automatic:true)
            if idle && !divider.isVisible {
                // The expanded bar may overflow behind the notch. These two
                // samples only authorize reattaching the divider. arrange()
                // checks the actual boundary before any move or collapse.
                slots = Self.detachedRecoverySlots(rows)
            } else if idle, let boundary = rows.first(where: { $0.id == dividerID }),
                      anchor(rows, at: boundary) != nil {
                let bar = placementRows(rows, boundary:boundary)
                let left = leftArrivals(bar, boundary:boundary)
                for item in left where item.eligible && item.visible && !arrivals.exhausted(item.id)
                    && item.attached(to:boundary.frame, in:left) {
                    repairable.insert(item.id)
                }
                slots = bar.map {
                    Slot($0.id, $0.key, left:$0.frame.midX < boundary.frame.minX)
                }
            }
            if layoutRecovery.ready(slots, hiding:Set(hidden.keys), repairable:repairable) { beginHiding() }
            return
        }
        guard !paused, canManage, !hidden.isEmpty || customLayout else { return }
        let boundary = rows.first { $0.id == dividerID }
        if folded && boundary == nil {
            recover(.layout, "Hiding paused because the divider is missing.")
            return
        }
        let hiding = Set(hidden.keys)
        let candidates = rows.compactMap { item -> HiddenRetry.Candidate? in
            guard let owner = failedOwners[item.id], item.key == owner, hiding.contains(owner),
                  item.visible else { return nil }
            if let boundary, abs(item.point.y - boundary.point.y) >= 5 { return nil }
            // A failed first hide still gets its bounded retry after detaching.
            return .init(id:item.id, owner:owner, pid:item.pid, frame:item.frame, divider:boundary?.frame ?? .null)
        }
        guard dragInputIsIdle(automatic:true) else { hiddenRetry.next([]); return }
        if let retry = hiddenRetry.next(candidates) {
            failedOwners.removeValue(forKey:retry)
            apply(keepFolded:true)
            return
        }
        guard let boundary else {
            // Detaching the idle divider is itself a membership change.
            // Only put it back for work that actually needs a new pass.
            if membershipChanged && (ordering(rows) != nil || rows.contains(where: {
                guard let key = $0.key else { return false }
                return hiding.contains(key) && failedOwners[$0.id] == nil
            })) { apply(keepFolded:true) }
            return
        }
        let skipping = skipped
        let mismatch = rows.contains { item in
            guard abs(item.frame.midY - boundary.point.y) < 5 else { return false }
            let slot = Slot(item.id, item.key, left: item.frame.midX < boundary.frame.minX)
            return placementMismatch(slot, visible: folded && item.visible,
                                     hiding: hiding, skipping: skipping)
        }
        if mismatch || (membershipChanged && (!folded || ordering(rows) != nil)) {
            apply(keepFolded:true)
        }
    }

    // Treat an uncertain placement as a reason to leave the bar expanded.
    private func apply(keepFolded:Bool = false, resuming: Bool = false) {
        guard checkAccess(), !busy, !activeMenu else { return }
        guard canManage, !paused else { expand(); return }
        clearLayoutDelay()
        guard !services.isPreview else { return }
        retryAfter = nil
        // Explicit edits and resume grant a fresh attempt. A targeted retry
        // or unrelated launch must leave other failures alone.
        if !keepFolded { clearFailures() }
        if hidden.isEmpty && origins.isEmpty && !customLayout {
            startup.end(defaults)
            expand()
            message = nil
            refresh()
            return
        }
        busy = true
        syncDivider()
        message = nil
        if showsIcon { button.button?.toolTip = "BarZen" }
        let token = generation
        // Hiding another icon never needs to expose the existing group.
        // Revealing an icon or restoring a layout can still require expansion.
        if !keepFolded || !folded { expand() }
        schedule { [self] in
            await arrange(token, resuming: resuming)
            if token == generation && !deferredLayout { await sortVisible(token) }
            guard token == generation else { return }
            busy = false
            startup.end(defaults, retry: deferredLayout)
            if !deferredLayout {
                layoutRecovery = LayoutRecovery()
                arrivals = ArrivalCheck()
            }
            refresh()
        }
    }

    // Rescan between drags. Never move a divider across a gap, an unknown
    // window, the BarZen button, or an icon from a different menu bar.
    private func bypassSource(for item: Item, boundary: Item, rows: [Item],
                              state: inout Bypass) -> Item? {
        guard item.visible, abs(item.frame.midY - boundary.point.y) < 5,
              item.frame.minX >= boundary.frame.maxX - 1 else { return nil }
        let neighbors = rows.filter {
            $0.id != item.id && $0.id != boundary.id && abs($0.frame.midY - boundary.point.y) < 5 &&
            $0.frame.midX > boundary.frame.maxX - 1 && $0.frame.midX < item.frame.midX
        }.sorted { $0.frame.minX < $1.frame.minX }
        var edge = boundary.frame.maxX
        var blockers = [Slot]()
        for neighbor in neighbors {
            guard neighbor.visible, abs(neighbor.frame.minX - edge) <= 1 else { return nil }
            blockers.append(Slot(neighbor.id, neighbor.key, left:false))
            edge = neighbor.frame.maxX
        }
        guard abs(item.frame.minX - edge) <= 1,
              let source = state.next(target:item.id, divider:boundary.id, between:blockers,
                                      hiding:Set(hidden.keys)) else { return nil }
        return source == boundary.id ? boundary : neighbors.last
    }

    private func remember(_ item: Item, owner: String, in rows: [Item]) {
        if origins.contains(where: { $0.window == item.id && $0.owner == owner }) { return }
        let next = rows.first {
            $0.frame.minX >= item.frame.maxX && $0.id != dividerID && $0.reachable(beside: MenuAnchor(icon: item))
        }
        origins.append(Origin(owner:owner, window:item.id, next:next?.id, nextOwner:next?.key))
        defaults.synchronize()
    }

    private func placementRows(_ rows: [Item], boundary: Item) -> [Item] {
        let placed = rows.filter { $0.visible || $0.key != nil || $0.id == dividerID }.map(\.frame)
        return rows.filter { item in
            // A discarded BarZen divider may linger in the WindowServer list.
            item.id != dividerID && item.id != buttonID && (item.pid != getpid() || item.visible) &&
            abs(item.frame.midY - boundary.point.y) < 5 &&
            !isIdleModule(owner:item.app?.bundleIdentifier, visible:item.visible,
                          identified:item.key != nil, frame:item.frame, placed:placed)
        }
    }

    private func leftArrivals(_ bar: [Item], boundary: Item) -> [Arrival] {
        bar.filter { $0.frame.midX < boundary.frame.minX }.map { row in
            let eligible = row.key.map { key in
                hidden[key] == nil && row.app?.isTerminated == false &&
                !origins.contains { $0.owner == key && $0.window == row.id }
            } ?? false
            return Arrival(row.id, frame:row.frame, visible:row.visible, eligible:eligible)
        }
    }

    private func arrange(_ token: Int, resuming: Bool) async {
        var checkGroup = !folded && (resuming || startup.isPending)
        let startedFolded = folded
        var attempted = Set<UInt32>()
        var retrying = Set<UInt32>()
        var startupScan = StartupScan()
        var check = PlacementCheck()
        var bypass = Bypass()
        var foldedBypass = Bypass()
        var reset = false
        while token == generation {
            try? await Task.sleep(for:.milliseconds(240))
            guard await waitForInput(token) else { return }
            guard checkAccess() else { return }
            let all = Item.bar()
            reconcileFailures(all)
            guard let boundary = all.first(where: { $0.id == dividerID }),
                  let handle = anchor(all, at: boundary) else {
                if resumingGroup {
                    resumingGroup = false
                    resetDivider()
                    continue
                }
                let hint = showsIcon ? "Hold ⌘ and drag BarZen closer to the clock, then resume."
                    : "Turn on the BarZen icon in Zen Suite → Menu Bar, then ⌘-drag it closer to the clock and resume."
                recover(.layout, hint); return
            }
            let bar = placementRows(all, boundary:boundary)
            let slots = bar.map { Slot($0.id, $0.key, left:$0.frame.midX < boundary.frame.minX) }
            let step = plan(effectiveSlots(slots,skipping:skipped),hiding:Set(hidden.keys))
            if resumingGroup {
                resumingGroup = false
                // A saved offset is only a hint. Discard it before attempting
                // to restore any unrelated item on the wrong side.
                if !currentLayout.acceptsUpdateBoundary(slots) {
                    resetDivider()
                    continue
                }
            }
            if step == .stop { startupScan = StartupScan() }
            guard let step = check.confirmed(step) else { continue }
            if (startup.isPending || checkGroup) && step != .stop {
                switch startupScan.observe(slots) {
                case .wait: continue
                case .deferPass:
                    delayLayout(.placement)
                    return
                case .ready:
                    startup.begin(defaults)
                    if checkGroup {
                        checkGroup = false
                        if case .move(_, true) = step, failedOwners.isEmpty,
                           let screen = NSScreen.screens.first,
                           let last = StartupScan.groupEnd(bar, boundary: boundary, hiding: Set(hidden.keys),
                               display: BarDisplay(frame: screen.frame, right: screen.auxiliaryTopRightArea,
                                                   desktopTop: screen.frame.maxY)) {
                            _ = await drag(boundary, beside: last, left: false, dividerID: dividerID)
                            guard token == generation else { return }
                            // The drop can land beyond the target. Revalidate
                            // every owner on the hidden side before folding.
                            resumingGroup = true
                            continue
                        }
                    }
                }
            }
            switch step {
            case .stop:
                if !reset {
                    reset = true
                    attempted.removeAll()
                    resetDivider()
                    continue
                }
                recover(.layout, "Hiding paused because an item could not be identified."); return
            case .expand:
                if folded { expand() }
                return
            case .collapse:
                let kept = Set(bar.filter {
                    $0.visible && $0.frame.minX >= boundary.frame.maxX && hidden[$0.key ?? ""] == nil
                }.map(\.id))
                divider.length = min(10000,(NSScreen.screens.map { $0.frame.width }.max() ?? 2048) * 2)
                folded = true
                var missed = [Item]()
                while true {
                    try? await Task.sleep(for:.milliseconds(300))
                    guard token == generation, checkAccess() else { return }
                    let after = Item.bar()
                    let visible = Set(after.filter(\.visible).map(\.id))
                    let remaining = Set(after.map(\.id))
                    guard let wall = after.first(where: { $0.id == dividerID }),
                          anchor(after, at: wall) != nil, kept.intersection(remaining).isSubset(of:visible) else {
                        recover(.layout, "Hiding paused because the layout changed."); return
                    }
                    missed = after.filter {
                        $0.visible && abs($0.point.y - wall.point.y) < 5 &&
                        failedOwners[$0.id] == nil && hidden[$0.key ?? ""] != nil
                    }
                    guard let target = missed.first, let owner = target.key else { break }
                    let rows = placementRows(after, boundary:wall) + after.filter { $0.id == buttonID }
                    guard let source = bypassSource(for:target, boundary:wall, rows:rows,
                                                    state:&foldedBypass) else { break }
                    guard dragInputIsIdle(automatic:true) else { delayLayout(.input); return }
                    remember(target, owner:owner, in:after)
                    guard await drag(source, beside:target, left:false, dividerID:dividerID) else {
                        if token == generation { delayAfterMiss() }
                        return
                    }
                }
                guard token == generation else { return }
                let late = missed.filter { !retrying.contains($0.id) }
                if !late.isEmpty && !startedFolded {
                    retrying.formUnion(late.map(\.id))
                    attempted.subtract(late.map(\.id))
                    expand()
                    continue
                }
                for item in missed {
                    skip(item)
                }
                return
            case let .move(id,left):
                guard let item = bar.first(where: { $0.id == id }),
                      let owner = item.key else {
                    recover(.layout, "Hiding paused. Could not verify placement."); return
                }
                // A held mouse prevents a Command-drag. Wait for the user's
                // gesture to finish instead of consuming the retry budget.
                if !dragInputIsIdle(automatic:true) { continue }
                if !left && !origins.contains(where: { $0.owner == owner && $0.window == id }) {
                    // Only repair live, identified arrivals. Never record the
                    // wrong side of the divider as their original position.
                    let arrivalsOnLeft = leftArrivals(bar, boundary:boundary)
                    switch arrivals.repair(id, folded:folded, divider:boundary.frame, left:arrivalsOnLeft) {
                    case .shiftDivider(let target):
                        if let anchor = bar.first(where: { $0.id == target }) {
                            _ = await drag(boundary, beside:anchor, left:true, dividerID:dividerID)
                        }
                        continue
                    case .reveal:
                        let firstVisible = bar.first {
                            $0.visible && $0.frame.minX >= boundary.frame.maxX - 1 &&
                            handle.left && $0.frame.minX < handle.item.frame.minX && $0.key != nil
                        }
                        await restore(item,in:all,fallback:firstVisible.map(MenuAnchor.init(icon:)) ?? handle)
                        continue
                    case nil:
                        if !reset { reset = true; attempted.removeAll(); resetDivider(); continue }
                        recover(.layout, "Could not move \(item.name) to the visible side."); return
                    }
                }
                if !attempted.insert(id).inserted {
                    if left {
                        if let source = bypassSource(for:item, boundary:boundary,
                                                     rows:bar + all.filter { $0.id == buttonID }, state:&bypass) {
                            attempted.remove(id)
                            guard await drag(source, beside:item, left:false, dividerID:dividerID) else {
                                if token == generation { delayAfterMiss() }
                                return
                            }
                            try? await Task.sleep(for:.milliseconds(280))
                            continue
                        }
                        if retrying.insert(id).inserted {
                            attempted.remove(id)
                            guard await drag(item,beside:handle.item,left:handle.left) else {
                                if token == generation { delayAfterMiss() }
                                return
                            }
                            try? await Task.sleep(for:.milliseconds(280))
                            continue
                        }
                    }
                    if left {
                        skip(item)
                        // Keep the original neighbor through a delayed retry.
                        continue
                    }
                    if !reset { reset = true; attempted.removeAll(); resetDivider(); continue }
                    recover(.layout, "Hiding paused. Could not restore an icon."); return
                }
                if !left {
                    await restore(item,in:all,fallback:handle)
                    if generation == token, Item.bar().contains(where: { $0.id == id && $0.visible }) {
                        origins.removeAll { $0.window == id && $0.owner == owner }
                    }
                    continue
                }
                remember(item, owner:owner, in:all)
                let first = bar.first { $0.frame.maxX <= boundary.frame.minX && $0.key != nil }
                let destination = retrying.contains(id) ? (first ?? boundary) : boundary
                let moved = await drag(item,beside:destination,left:true)
                if !moved && generation == token {
                    // No event was sent. The owner did not refuse a move.
                    guard checkAccess() else { return }
                    delayAfterMiss()
                    return
                }
            }
        }
    }

    func open(_ id: UInt32, owner: String, right: Bool = false) {
        guard checkAccess(), !busy, !activeMenu, canManage, hidden[owner] != nil,
              !services.isPreview else { return }
        menuFailure = nil
        guard let original = Item.bar().first(where: { $0.id == id && $0.key == owner }) else {
            refresh()
            message = "This menu changed. Choose an available icon."
            return
        }
        activeMenu = true
        closePanel()
        let token = generation
        schedule { [self] in
            var failure: String? = "Couldn’t open menu"
            defer {
                if token == generation {
                    activeMenu = false
                    if let failure {
                        menuFailure = MenuFailure(owner: owner, window: id, secondary: right, reason: failure)
                        showFailure()
                    }
                }
            }
            guard await waitForInput(token), checkAccess() else { return }
            let all = Item.bar()
            guard generation == token,
                  let item = all.first(where: { $0.id == id && $0.pid == original.pid && $0.key == owner }) else { return }
            let borrowed = folded && !item.visible
            if !item.visible {
                guard !paused, let wall = all.first(where: { $0.id == dividerID }),
                      let handle = anchor(all, at: wall),
                      await drag(item, beside:handle.item, left:handle.left, automatic:false) else { return }
            }
            if let target = await settled(item, visible:true, token:token) {
                let before = target.openWindows()
                guard checkAccess(), generation == token else { return }
                let pressed = !right && target.pressAccessible()
                if pressed || target.press(right:right) {
                    failure = nil
                    await waitForClose(target, before:before, token:token)
                }
            } else {
                failure = "Not enough space"
            }
            guard generation == token, borrowed, folded else { return }
            guard await waitForInput(token) else { return }
            let rows = Item.bar()
            guard let source = rows.first(where: { $0.id == id && $0.pid == original.pid && $0.key == owner }) else { return }
            if let divider = rows.first(where: { $0.id == dividerID }) {
                if source.frame.maxX <= divider.frame.minX { return }
                if await drag(source, beside:divider, left:true, automatic:false),
                   await settled(source, visible:false, token:token) != nil { return }
            }
            if generation == token {
                retryAfter = ProcessInfo.processInfo.systemUptime + 3
                message = "\(source.name) remains in the menu bar."
            }
        }
    }

    private func settled(_ item:Item, visible:Bool, token:Int) async -> Item? {
        for _ in 0..<12 {
            guard generation == token else { return nil }
            let rows = Item.bar()
            guard let live = rows.first(where:{ $0.id == item.id && $0.pid == item.pid && $0.key == item.key }) else { return nil }
            if live.visible == visible {
                if visible {
                    if let wall = rows.first(where: { $0.id == dividerID }) {
                        if let handle = anchor(rows, at: wall), live.frame.minX >= wall.frame.maxX - 1,
                           live.reachable(beside: handle) { return live }
                    } else if !folded && live.reachable(beside: MenuAnchor(icon: live)) { return live }
                }
                if !visible, let boundary = rows.first(where:{ $0.id == dividerID }),
                   live.frame.maxX <= boundary.frame.minX { return live }
            }
            try? await Task.sleep(for:.milliseconds(25))
        }
        return nil
    }

    private func waitForClose(_ target:Item, before:Set<UInt32>, token:Int) async {
        let start = ProcessInfo.processInfo.systemUptime
        var state = MenuLifetime()
        while generation == token && target.app?.isTerminated == false {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let visible = !target.openWindows().subtracting(before).isEmpty
            if state.shouldReturn(visible:visible, elapsed:elapsed) { return }
            // A long-lived floating window should not lock out the switcher forever.
            if elapsed >= 120 { return }
            try? await Task.sleep(for:.milliseconds(elapsed < 10 ? 55 : 150))
        }
    }
}
