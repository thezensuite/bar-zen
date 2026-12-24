import ZenModule
import Sparkle
import ZenCompatibility
import ZenUI
import ZenSystem
import AppKit
import SwiftUI
import Carbon.HIToolbox

// Optional host capability. The host and plugin can be updated in either order.
// Standalone sessions and hosts predating this notification keep their button.
@MainActor
final class MenuIconPreference: NSObject {
    static let request = Notification.Name("com.thezensuite.BarZen.menuIcon.v1")
    private let center: NotificationCenter
    private var update: ((Bool, NSStatusItem?) -> Void)?

    init(center: NotificationCenter = .default) { self.center = center }

    func start(standalone: Bool, update: @escaping (Bool, NSStatusItem?) -> Void) {
        stop()
        guard !standalone else { return }
        self.update = update
        center.addObserver(self, selector: #selector(receive), name: Self.request, object: nil)
    }

    func stop() {
        center.removeObserver(self)
        update = nil
    }

    @objc private func receive(_ note: Notification) {
        guard let request = note.object as? NSMutableDictionary,
              let visible = request["visible"] as? Bool, let update else { return }
        update(visible, request["anchor"] as? NSStatusItem)
        request["handled"] = true
    }
}

// Optional host notification for Restart & Update. Sparkle handles both
// standalone updates and updates to the Suite executable.
@MainActor
final class UpdateRestart: NSObject {
    private let center: NotificationCenter
    private(set) var requested = false

    init(center: NotificationCenter = .default) { self.center = center }

    func start(standalone: Bool) {
        stop()
        requested = false
        center.addObserver(self, selector: #selector(willRestart), name: .SUUpdaterWillRestart, object: nil)
        if !standalone {
            center.addObserver(self, selector: #selector(willRestart),
                name: Notification.Name("com.thezensuite.ZenSuite.willRestartForUpdate.v1"), object: nil)
        }
    }

    @objc private func willRestart() { requested = true }
    func stop() { center.removeObserver(self) }
}

@MainActor
final class Controller: NSObject, ZenSession, NSWindowDelegate {
    let model: Manager
    let context: ZenModuleContext
    private var handler: ZenHotKeyHandler?
    private var active = false
    private let iconPreference = MenuIconPreference()
    private var iconImage: NSImage?
    private let updateRestart = UpdateRestart()

    init(context: ZenModuleContext) {
        self.context = context
        model = Manager(services: context.services, defaults: context.defaults)
    }

    let panel = ZenPanel()
    private var settingsWindow: NSWindow?
    var hotkey: ZenShortcut?
    var click: Any?
    var escape: Any?
    var timer: Timer?
    var sizing: NSKeyValueObservation?

    func start() {
        if !context.services.isPreview { SuiteAction.start() }
        active = true
        panel.delegate = self
        model.closePanel = { [weak self] in self?.dismiss() }
        ZenStatusMenu.configure(model.button, product: "BarZen", fallback: "menubar.rectangle",
                                target: self, action: #selector(toggle))
        iconImage = model.button.button?.image
        iconPreference.start(standalone: context.standalone) { [weak self] visible, anchor in
            guard let self else { return }
            self.model.setIconVisible(visible, image: self.iconImage, suite: anchor)
            if self.panel.isVisible, let view = self.panel.contentView {
                self.place(view.fittingSize)
            }
        }
        model.showFailure = { [weak self] in
            guard let self, self.active, !self.model.editing, dragInputIsIdle() else { return }
            self.present()
        }
        model.retryShortcut = { [weak self] in self?.registerRecoveryShortcut() }
        registerRecoveryShortcut()
        escape = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            if let panel = self?.panel, panel.isKeyWindow,
               Self.selectAllSearchText(event, in: panel) { return nil }
            if self?.panel.isKeyWindow == true && ZenStatusMenu.isSettingsShortcut(event) {
                self?.openSettings()
                return nil
            }
            if self?.panel.isVisible == true && event.keyCode == 53 { self?.dismiss(); return nil }
            return event
        }
        guard model.supported else {
            if !model.defaults.bool(forKey:"welcomed") { present() }
            return
        }
        model.prepareForLaunch()
        timer = Timer.scheduledTimer(withTimeInterval:2,repeats:true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.active else { return }
                if self.hotkey == nil { self.registerRecoveryShortcut() }
                self.model.tick()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(screenChange),
            name:NSWorkspace.didWakeNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(screenChange),
            name:NSApplication.didChangeScreenParametersNotification,object:nil)
        updateRestart.start(standalone: context.standalone)
        model.refresh()
        model.applySavedLayout()
        if !model.defaults.bool(forKey:"welcomed") || model.paused {
            model.defaults.set(true,forKey:"welcomed")
            present()
        }
    }

    // A nonactivating panel cannot rely on an application Edit menu.
    static func selectAllSearchText(_ event: NSEvent, in panel: ZenPanel) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command,
              let field = panel.initialFirstResponder as? PanelSearchInput.Field,
              let editor = field.currentEditor(), panel.firstResponder === editor else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        guard key == "a" || (event.keyCode == kVK_ANSI_A && key.first?.isASCII != true) else { return false }
        editor.selectAll(nil)
        return true
    }

    private func registerRecoveryShortcut() {
        guard active, model.supported, hotkey == nil else { return }
        if handler == nil {
            handler = ZenHotKeyHandler(signature: 0x425A454E) { [weak self] id in
                guard id == 1 else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.active else { return }
                    self.model.recover(.manual)
                }
            }
        }
        if handler != nil {
            hotkey = ZenShortcut(keyCode: kVK_ANSI_H, modifiers: UInt32(controlKey | optionKey | cmdKey),
                                 signature: 0x425A454E)
        }
        model.setShortcutAvailable(hotkey != nil)
    }

    @objc func screenChange() {
        model.screenChanged()
    }
    func presentFeature() { present() }

    func settingsView() -> AnyView {
        context.settings(BarSettings(model: model)
            .onAppear { self.model.editing = true }
            .onDisappear { self.model.editing = false })
    }

    func stop() async {
        SuiteAction.stop()
        active = false
        iconPreference.stop()
        updateRestart.stop()
        timer?.invalidate()
        timer = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        if let escape { NSEvent.removeMonitor(escape) }
        escape = nil
        hotkey = nil
        handler = nil
        dismiss()
        panel.delegate = nil
        settingsWindow?.close()
        settingsWindow = nil
        model.button.button?.isEnabled = false
        await model.shutdown(restarting:updateRestart.requested)
    }

    @objc func toggle() {
        guard model.showsIcon else { return }
        if ZenStatusMenu.isSecondaryClick(NSApp.currentEvent) {
            dismiss()
            let menu = NSMenu()
            if model.showsHidingControls {
                let action = menu.addItem(withTitle: model.paused ? "Resume Hiding" : "Pause Hiding",
                                          action: #selector(toggleHiding), keyEquivalent: "")
                action.target = self
                menu.autoenablesItems = false
                action.isEnabled = !model.paused || (model.canManage && !model.busy && !model.activeMenu)
            }
            ZenStatusMenu.append(to: menu, product: "BarZen", target: self, settings: #selector(openSettings),
                                 includeQuit: context.standalone)
            ZenStatusMenu.present(menu, on: model.button)
        } else if panel.isVisible { dismiss() } else {
            present()
        }
    }

    @objc func toggleHiding() {
        if model.paused { model.resume() } else { model.recover(.manual) }
    }

    @objc func openSettings() {
        dismiss()
        if let request = context.requestSettings { request(); return }
        settingsWindow?.close()
        model.refresh()
        model.editing = true
        let window = ZenSettingsWindow.make(product: "BarZen", delegate: self) { settingsView() }
        settingsWindow = window
        ZenSettingsWindow.show(window)
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === settingsWindow {
            model.editing = false
            settingsWindow = nil
        }
    }

    func place(_ size:CGSize) {
        guard active else { return }
        let window = model.anchorItem?.button?.window
        guard let screen = window?.screen ?? NSScreen.main else { return }
        let rect = screen.visibleFrame
        let live = model.supported && model.showsIcon
            ? Item.bar().first { $0.id == model.buttonID && $0.visible }?.point.x : nil
        let anchor = live ?? window?.frame.midX ?? rect.maxX
        let x = min(max(rect.minX+6,anchor-size.width/2),rect.maxX-size.width-6)
        panel.setFrame(CGRect(x:floor(x),y:rect.maxY-ceil(size.height)-6,width:size.width,height:ceil(size.height)),display:true)
    }
    func present() {
        model.refresh()
        if panel.isVisible { if let view = panel.contentView { place(view.fittingSize) }; return }
        let host = NSHostingView(rootView:Dashboard(model:model, openSettings: { [weak self] in self?.openSettings() }))
        panel.contentView = host
        place(host.fittingSize)
        sizing = host.observe(\.fittingSize,options:[.new]) { [weak self] _, change in
            guard let size = change.newValue else { return }
            DispatchQueue.main.async { [weak self] in self?.place(size) }
        }
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline:.now()+0.4) { [weak self,weak host] in
            if let host { self?.place(host.fittingSize) }
        }
        if model.showsIcon { model.button.button?.highlight(true) }
        click = NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown]) { [weak self] event in
            if event.cgEvent?.getIntegerValueField(.eventSourceUserData) != 0x425A454E { self?.dismiss() }
        }
    }
    func dismiss() {
        if let click { NSEvent.removeMonitor(click); self.click=nil }
        sizing = nil
        panel.orderOut(nil)
        panel.contentView = nil
        model.button.button?.highlight(false)
    }
}
