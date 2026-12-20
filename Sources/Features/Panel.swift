import SwiftUI
import ZenUI

struct Dashboard: View {
    @ObservedObject var model: Manager
    let openSettings: () -> Void
    @Environment(\.colorScheme) var scheme
    @State private var frames = [String:CGRect]()
    @State private var destination: String?
    @State private var search = PanelSearch()
    var hidden: [Tile] { model.tiles.filter { model.hidden[$0.id] != nil } }
    var fill: Color { .primary.opacity(scheme == .dark ? 0.075 : 0.05) }

    var body: some View {
        let hidden = self.hidden
        let canSearch = model.canManage && !hidden.isEmpty
        let shown = search.results(in: hidden)
        let selected = search.target(in: hidden)?.owner
        VStack(spacing: 10) {
            HStack {
                ZStack(alignment: .leading) {
                    if !search.active {
                        Text("BarZen").font(.system(size:15,weight:.semibold))
                    }
                    if canSearch {
                        PanelSearchInput(
                            edit: { search.edit($0, in: self.hidden) },
                            move: { search.move(forward: $0, in: self.hidden) },
                            submit: {
                                guard let target = search.target(in: self.hidden) else { return }
                                model.open(target.window, owner: target.owner)
                            }
                        ).frame(maxWidth: .infinity)
                    }
                }
                if selected != nil {
                    Text("↑↓  ↩").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                ZenSettingsButton(action: openSettings)
            }.padding(.horizontal,8).frame(height:27)
            if !model.supported {
                Text("Menu bar management requires macOS 15 or 26.").font(.callout)
            } else if !model.trusted {
                VStack(alignment:.leading,spacing:7) {
                    Text("Allow BarZen in Accessibility to move icons and open menus.")
                        .fixedSize(horizontal:false,vertical:true)
                    Button("Open Accessibility Settings…",action:model.permissions)
                }.frame(maxWidth:.infinity,alignment:.leading).padding(10).background(fill,in:RoundedRectangle(cornerRadius:11))
            } else if !model.emergencyAvailable {
                ShortcutNotice(model: model)
            }
            if let message = model.message {
                Text(message).font(.callout).fixedSize(horizontal:false,vertical:true).foregroundStyle(.secondary)
            }
            LayoutFeedback(model: model)
            if !model.supported {
                Button("Open Settings…", action: openSettings)
            } else if search.active && shown.isEmpty {
                Text("No matching icons").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 20)
                    .background(fill, in: RoundedRectangle(cornerRadius: 13))
            } else if shown.isEmpty {
                VStack(spacing:10) {
                    Image(systemName:"menubar.arrow.up.rectangle").font(.system(size:27)).foregroundStyle(.secondary)
                    Text("No hidden icons").font(.headline)
                    Button("Choose Icons…", action: openSettings)
                }.frame(maxWidth:.infinity).padding(.vertical,20).background(fill,in:RoundedRectangle(cornerRadius:13))
            } else {
                let cols = model.size == .large ? 3 : 4
                let rows = (shown.count + cols - 1) / cols
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:4),count:cols),spacing:6) {
                            ForEach(shown) { tile in
                                Cell(model:model,tile:tile,frames:frames,destination:$destination,
                                     searching:search.active,selected:selected == tile.id)
                                    .background(GeometryReader { geo in
                                        Color.clear.preference(key:CellBounds.self,
                                            value:[tile.id:geo.frame(in:.named("grid"))])
                                    })
                            }
                        }.padding(6)
                            .coordinateSpace(name:"grid")
                            .onPreferenceChange(CellBounds.self) { frames = $0 }
                    }.frame(height:min(288,CGFloat(rows * (model.size.rawValue + 36) + 8)))
                    .onChange(of: selected) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }.background(fill,in:RoundedRectangle(cornerRadius:13))
            }
            if model.showsHidingControls {
                Button {
                    if model.paused { model.resume() } else { model.recover() }
                } label: {
                    HStack {
                        Image(systemName:model.paused ? "eye.slash" : "eye")
                        Text(model.paused ? "Resume Hiding" : "Pause Hiding")
                        Spacer()
                        if !model.paused { Text("⌃⌥⌘H").foregroundStyle(.secondary) }
                    }.padding(.horizontal,12).frame(height:36).background(fill,in:RoundedRectangle(cornerRadius:10))
                }.buttonStyle(.plain).disabled(model.paused && (!model.canManage || model.busy || model.activeMenu))
            }
        }.padding(12).frame(width:326).zenPanelStyle()
            .onChange(of: canSearch) { _, allowed in
                if !allowed { search = PanelSearch() }
            }
    }

}

@MainActor
struct BarSettings: View {
    @ObservedObject var model: Manager
    var initial: ZenSection = .primary
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZenSettings(tabs: ZenTabs("Layout"), services: model.services, height: 552,
                    accessibilityHint: model.supported ? "Allow BarZen to move icons and open their menus." : nil,
                    permissions: model.permissions, initial: initial) { _ in
            layout
        } footer: {
            if model.showsHidingControls {
                Button {
                    if model.paused { model.resume() } else { model.recover() }
                } label: {
                    Label(model.paused ? "Resume Hiding" : "Pause Hiding",
                          systemImage: model.paused ? "play.fill" : "pause.fill")
                }.disabled(model.paused && (!model.canManage || model.busy || model.activeMenu))
                if !model.paused { Text("⌃⌥⌘H").foregroundStyle(.secondary) }
            }
            if model.busy { ProgressView().controlSize(.small) }
        }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if !model.services.isPreview { model.refresh() }
            }
    }

    private var layout: some View {
        let fill = Color.primary.opacity(scheme == .dark ? 0.075 : 0.05)
        return VStack(spacing: 12) {
            if !model.supported {
                VStack(spacing: 8) {
                    Image(systemName: "menubar.rectangle").font(.title)
                    Text("Menu bar management requires macOS 15 or 26.").font(.headline)
                    Text("Your saved layout is unchanged. Check for updates in System.")
                        .foregroundStyle(.secondary)
                }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 24)
            } else if !model.trusted {
                Button("Enable Accessibility to move icons…", action: model.permissions)
            } else if !model.emergencyAvailable {
                ShortcutNotice(model: model)
            }
            if let message = model.message {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            if model.supported {
                LayoutFeedback(model: model, compact: true)
                LayoutEditor(model:model, fill:fill)
                HStack {
                    Label("Icon size", systemImage: "square.grid.2x2")
                    Spacer()
                    Picker("Icon size", selection: $model.size) {
                        ForEach(Scale.allCases, id: \.self) { Text($0.label).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 208)
                }.padding(.horizontal, 14).frame(height: 46)
                    .background(fill, in: RoundedRectangle(cornerRadius: 12))
            }
            Spacer(minLength: 0)
        }.padding(20)
    }
}

private struct ShortcutNotice: View {
    @ObservedObject var model: Manager
    var body: some View {
        HStack {
            Text("Free up ⌃⌥⌘H to enable hiding.").font(.callout)
            Button("Retry", action: model.retryShortcut)
        }
    }
}

private struct IssueBadge: View {
    @ObservedObject var model: Manager
    let tile: Tile

    var body: some View {
        if let issue = model.issue(for: tile), issue != .unavailable {
            Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .background(.background, in: Circle())
                .accessibilityLabel(issue.rawValue)
        }
    }
}

private struct LayoutFeedback: View {
    @ObservedObject var model: Manager
    var compact = false
    @State private var confirmingRestore = false

    var body: some View {
        let affected = model.tiles.filter { model.issue(for: $0) != nil }
        if model.canManage {
            if !model.paused && !model.activeMenu {
                if let delay = model.layoutDelay {
                    HStack {
                        Text(delay == .input ? "Waiting for a break in input…" : "Layout changed. Retrying…")
                            .foregroundStyle(.secondary).fixedSize(horizontal:false, vertical:true)
                        Spacer(minLength: 4)
                        Button("Retry") { model.resumePendingLayout(manual:true) }
                            .controlSize(.small).disabled(model.busy)
                    }.font(.callout)
                } else if model.busy {
                    Text("Applying layout…").font(.callout).foregroundStyle(.secondary)
                }
            }
            if model.paused && model.message == nil {
                Text("Hiding paused. Changes apply when you resume.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let failure = model.menuFailure,
               let tile = model.tiles.first(where: { $0.id == failure.owner && $0.keys.contains(failure.window) }) {
                HStack {
                    Text(tile.name + " · " + failure.reason).lineLimit(2)
                    Spacer()
                    Button("Try Again") {
                        model.open(failure.window, owner: failure.owner, right: failure.secondary)
                    }
                }.font(.callout).disabled(model.busy || model.activeMenu)
            }
            if !affected.isEmpty {
                let issues = ScrollView {
                    VStack(spacing: 6) {
                        ForEach(affected) { tile in
                            if let issue = model.issue(for: tile) {
                                HStack(spacing: 6) {
                                    Text(tile.name).lineLimit(1).help(tile.name)
                                    Spacer(minLength: 0)
                                    Text(issue.rawValue).fixedSize()
                                    if issue != .unavailable {
                                        Button("Retry") { model.retry(tile) }
                                            .accessibilityLabel("Retry " + tile.name)
                                    }
                                }.frame(height: 24)
                            }
                        }
                    }.padding(.horizontal, 10).padding(.vertical, 6)
                }
                .frame(height: CGFloat(min(affected.count, 3) * 30 + 6))
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                .font(.callout).controlSize(.small).disabled(model.busy || model.activeMenu)
                if compact && affected.count > 1 {
                    DisclosureGroup("\(affected.count) icons need attention") { issues }
                        .font(.callout)
                } else {
                    issues
                }
            }
            if model.canRestore && (model.paused || !affected.isEmpty || model.message != nil) {
                Button("Restore Last Working Layout…") { confirmingRestore = true }
                    .disabled(model.busy || model.activeMenu)
                    .alert("Restore the last working layout?", isPresented: $confirmingRestore) {
                        Button("Cancel", role: .cancel) {}
                        Button("Restore", action: model.restoreVerified)
                    } message: {
                        Text("This replaces your current icon order and hidden selections.")
                    }
            }
        }
    }
}

private struct LayoutEditor: View {
    @ObservedObject var model: Manager
    let fill: Color
    @State private var bounds = [String:CGRect]()
    @GestureState private var drag: (id:String,point:CGPoint)?
    private let space = "layoutEditor"

    var body: some View {
        let hidden = model.tiles.filter { model.hidden[$0.id] != nil }
        let visible = model.tiles.filter { model.hidden[$0.id] == nil }
        let rows = max(1,(hidden.count+4)/5) + max(1,(visible.count+4)/5)
        ScrollView {
            VStack(spacing:12) {
                section("Menu Bar",visible,false)
                section("Hidden",hidden,true)
            }
            .overlay(alignment:.topLeading) {
                if let drag, let tile = model.tiles.first(where: { $0.id == drag.id }) {
                    icon(tile).padding(7).background(.regularMaterial,in:RoundedRectangle(cornerRadius:12))
                        .shadow(radius:5,y:2).position(drag.point).allowsHitTesting(false)
                }
            }
            .coordinateSpace(name:space)
            .onPreferenceChange(CellBounds.self) { bounds = $0 }
        }.frame(maxHeight: CGFloat(80 + rows * 72))
        Text("Drag icons to rearrange or hide them.")
            .font(.caption).foregroundStyle(.secondary)
    }

    func icon(_ tile:Tile) -> some View {
        Image(nsImage:tile.icon).resizable().scaledToFit()
            .padding(tile.system ? 3 : 0).frame(width:40,height:40)
    }

    func measure(_ id:String) -> some View {
        GeometryReader { geo in
            Color.clear.preference(key:CellBounds.self,value:[id:geo.frame(in:.named(space))])
        }
    }

    func zone(_ hidden:Bool) -> String { hidden ? ":hidden" : ":visible" }
    func destination(_ point:CGPoint) -> String? {
        model.tiles.first { bounds[$0.id]?.contains(point) == true }?.id
    }

    func section(_ title:String,_ tiles:[Tile],_ hidden:Bool) -> some View {
        let over = drag.map { bounds[zone(hidden)]?.contains($0.point) == true &&
            !(hidden && $0.id == model.handleKey) } ?? false
        return VStack(alignment:.leading,spacing:5) {
            HStack {
                Text(title).font(.headline)
                Text(String(tiles.count)).foregroundStyle(.secondary).font(.caption)
                Spacer()
            }.padding(.horizontal,6)
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:4),count:5),spacing:4) {
                ForEach(tiles) { tile in
                    VStack(spacing:3) {
                        icon(tile).overlay(alignment: .topTrailing) { IssueBadge(model: model, tile: tile) }
                        Text(tile.name).font(.system(size:11)).lineLimit(1)
                    }
                    .frame(maxWidth:.infinity).frame(height:68)
                    .opacity(drag?.id == tile.id ? 0.25 : tile.running ? 1 : 0.45)
                    .background(measure(tile.id))
                    .background(over && drag.map({destination($0.point) == tile.id}) == true
                                ? Color.accentColor.opacity(0.24) : .clear,in:RoundedRectangle(cornerRadius:9))
                    .contentShape(Rectangle())
                    .help(tile.name + (tile.running ? "" : " · Currently unavailable"))
                    .gesture(DragGesture(minimumDistance:4,coordinateSpace:.named(space))
                        .updating($drag) { value,state,_ in state = (tile.id,value.location) }
                        .onEnded { value in
                            for hide in [false,true] where bounds[zone(hide)]?.contains(value.location) == true {
                                model.placeTile(tile,hidden:hide,onto:destination(value.location))
                            }
                        })
                    .contextMenu {
                        if tile.id != model.handleKey {
                            if model.issue(for: tile) == .visible || model.issue(for: tile) == .order {
                                Button("Retry") { model.retry(tile) }
                            }
                            Button(hidden ? (tile.running ? "Restore to Menu Bar" : "Remove from Layout") : "Hide") {
                                model.placeTile(tile,hidden:!hidden,onto:nil)
                            }
                        }
                    }
                    .accessibilityAction(named:Text(hidden ? "Restore to Menu Bar" : "Hide")) {
                        model.placeTile(tile,hidden:!hidden,onto:nil)
                    }
                }
            }
            .frame(minHeight:68)
            .overlay {
                if tiles.isEmpty { Text("Drop icons here").foregroundStyle(.secondary).font(.callout) }
            }
            .padding(6)
            .background(fill,in:RoundedRectangle(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(over ? Color.accentColor : .clear,lineWidth:1.5))
        }.background(measure(zone(hidden)))
            .disabled(model.busy || model.activeMenu || !model.canManage)
    }
}

private struct CellBounds: PreferenceKey {
    static var defaultValue: [String:CGRect] = [:]
    static func reduce(value: inout [String:CGRect], nextValue: () -> [String:CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, newer in newer })
    }
}

private struct Cell: View {
    @ObservedObject var model: Manager
    let tile: Tile
    let frames: [String:CGRect]
    @Binding var destination: String?
    let searching: Bool
    let selected: Bool
    @State private var hover = false
    @GestureState private var offset = CGSize.zero
    var body: some View {
        let side = CGFloat(model.size.rawValue)
        VStack(spacing:3) {
            Image(nsImage:tile.icon).resizable().interpolation(.high).scaledToFit().padding(tile.system ? 4 : 0).frame(width:side,height:side)
                .overlay(alignment: .topTrailing) { IssueBadge(model: model, tile: tile) }
            Text(tile.name).font(.system(size:11,weight:.medium)).lineLimit(1).truncationMode(.tail)
        }.frame(maxWidth:.infinity).frame(height:side+30)
            .background(Color.primary.opacity(hover ? 0.12 : 0),in:RoundedRectangle(cornerRadius:10))
            .contentShape(Rectangle())
            .opacity(tile.running ? 1 : 0.42)
            .overlay(RoundedRectangle(cornerRadius:10)
                .strokeBorder(Color.accentColor.opacity(selected || destination == tile.id ? 0.9 : 0),lineWidth:2))
            .offset(offset)
            .zIndex(offset == .zero ? 0 : 1)
            .help(tile.running ? tile.name + (searching ? "" : " · Drag to reorder") : tile.name+" · Not running")
            .onHover { hover = $0 }
            .gesture(DragGesture(minimumDistance:5,coordinateSpace:.named("grid"))
                .updating($offset) { drag, state, _ in state = drag.translation }
                .onChanged { drag in
                    destination = frames.first { $0.value.contains(drag.location) }?.key
                }
                .onEnded { drag in
                    destination = nil
                    if let id = frames.first(where: { $0.value.contains(drag.location) })?.key, tile.id != id {
                        model.reorder(tile.id,id)
                    }
                }, including: searching ? .none : .all)
            .onTapGesture { if let id = tile.keys.first { model.open(id, owner: tile.id) } }
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { if let id = tile.keys.first { model.open(id, owner: tile.id) } }
            .contextMenu {
                ForEach(Array(tile.keys.enumerated()),id:\.element) { pair in
                    Button("Open Menu"+(tile.keys.count > 1 ? " \(pair.offset+1)" : "")) { model.open(pair.element, owner: tile.id) }
                    Button("Secondary Menu"+(tile.keys.count > 1 ? " \(pair.offset+1)" : "")) { model.open(pair.element, owner: tile.id, right: true) }
                }
                Divider()
                if model.issue(for: tile) == .visible {
                    Button("Retry") { model.retry(tile) }
                }
                Button(tile.running ? "Restore to Menu Bar" : "Remove from Layout") { model.toggle(tile) }
            }
    }
}
