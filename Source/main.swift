// MenuStack: hide menu bar icons and reach them from a vertical list.

import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    let model = Model()
    let prefs = Preferences()
    let updater = Updater()
    private var statusItem: NSStatusItem!
    private var panel: PanelController!
    private var hotkey: Hotkey!
    private var settingsWindow: NSWindow?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.autosaveName = "MenuStack"
        statusItem.behavior = []
        // An item dragged out of the menu bar in an older version stays out after a relaunch unless shown again.
        statusItem.isVisible = true
        if let button = statusItem.button {
            button.image = StatusIcon.image()
            button.setAccessibilityLabel("MenuStack")
            button.toolTip = "MenuStack"
            button.target = self
            button.action = #selector(statusClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        panel = PanelController(model: model)
        // The icon's arrow points up while MenuStack's list or an app's menu is open.
        // While an app's menu is shown in the list's place, the icon becomes that app's icon.
        panel.onIconChange = { [weak self] state in
            switch state {
            case .closed: self?.statusItem.button?.image = StatusIcon.image(open: false)
            case .list: self?.statusItem.button?.image = StatusIcon.image(open: true)
            case .app(let image): self?.statusItem.button?.image = image
            }
        }
        model.anchorRect = { [weak self] in self?.statusAnchor() }
        model.showMenu = { [weak self] menu in self?.showFromIcon(menu) }
        panel.openSettings = { [weak self] in self?.showSettings() }
        panel.availableUpdate = { [weak self] in self?.updater.updateAvailable?.description }
        panel.installUpdate = { [weak self] in self?.updateNow() }

        hotkey = Hotkey { [weak self] in self?.togglePanel(fromHotkey: true) }
        prefs.onShortcutChange = { [weak self] id in self?.applyShortcut(id) }
        applyShortcut(prefs.shortcutID)

        // Ctrl-C and kill quit normally, so hidden icons come back.
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }

        if !model.axTrusted || !model.listAccess || !UserDefaults.standard.bool(forKey: "setupShown") {
            UserDefaults.standard.set(true, forKey: "setupShown")
            showSettings()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.restoreAll(forget: false)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    private func statusAnchor() -> NSRect? {
        guard let button = statusItem.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func applyShortcut(_ id: String) {
        let ok = hotkey.set(ShortcutPreset.preset(id: id))
        prefs.shortcutTaken = !ok
    }

    @objc private func statusClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            togglePanel(fromHotkey: false)
        }
    }

    private func togglePanel(fromHotkey: Bool) {
        if panel.isOpen { panel.close(); return }
        // A click on the icon while the panel is open closes it via resign-key first; don't reopen at once.
        if !fromHotkey, Date().timeIntervalSince(panel.closedAt) < 0.25 { return }
        var anchor: NSRect?
        if let button = statusItem.button, let window = button.window {
            let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
            let mouseScreen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            if !fromHotkey || mouseScreen?.frame.intersects(rect) == true { anchor = rect }
        }
        panel.show(below: anchor)
    }

    /// Shows a menu from MenuStack's icon (as its own menu would be) and returns when it closes.
    private func showFromIcon(_ menu: NSMenu) {
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func showMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "Open MenuStack", action: #selector(openPanelFromMenu), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(openSettingsFromMenu), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        if let v = updater.updateAvailable {
            menu.addItem(withTitle: "Update to \(v.description)…", action: #selector(updateNow), keyEquivalent: "").target = self
        } else {
            menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "Restore All Icons", action: #selector(restoreAll), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit MenuStack", action: #selector(quit), keyEquivalent: "q").target = self
        statusItem.menu = menu
        statusItem.button?.image = StatusIcon.image(open: true)
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
        statusItem.button?.image = StatusIcon.image(open: panel.isOpen)
    }

    @objc private func openPanelFromMenu() { togglePanel(fromHotkey: false) }
    @objc private func openSettingsFromMenu() { showSettings() }
    @objc private func checkForUpdates() { updater.check(); showSettings() }
    /// One click: download, verify and install the update; Settings shows the progress and any problem.
    @objc private func updateNow() { updater.update(); showSettings() }
    @objc private func restoreAll() { model.restoreAll(forget: true) }
    @objc private func quit() { NSApp.terminate(nil) }

    func showSettings() {
        if settingsWindow == nil {
            let view = SettingsView(model: model, prefs: prefs, updater: updater, quit: { NSApp.terminate(nil) })
            let host = NSHostingController(rootView: view)
            // The form scrolls inside the window; without this the window grows to the form's full height.
            host.sizingOptions = []
            let window = NSWindow(contentViewController: host)
            window.title = "MenuStack"
            window.identifier = SettingsWindow.identifier
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 440, height: 360)
            window.setContentSize(NSSize(width: 500, height: 640))
            window.center()
            // Remembers the size and place you leave it at, then keeps it on the screen it opens on. (A new name:
            // 1.0.2 and earlier saved the window at the form's full height.)
            window.setFrameAutosaveName("MenuStackSettingsWindow")
            if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
                window.setFrame(SettingsFrame.clamp(window.frame, to: visible), display: false)
            }
            // A normal window: never shown over a full-screen app, never on every Space.
            window.level = .normal
            window.collectionBehavior = [.managed, .participatesInCycle, .fullScreenNone]
            window.delegate = self
            settingsWindow = window
        }
        model.refresh()
        updater.checkIfDue()
        // While Settings is open MenuStack acts as a regular app (Dock icon, app menu), so macOS shows the window
        // on a desktop Space and switches there instead of floating it over a full-screen app.
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
            if NSApp.mainMenu == nil { NSApp.mainMenu = Self.mainMenu() }
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === settingsWindow else { return }
        NSApp.setActivationPolicy(.accessory)
    }

    /// The app menu shown while Settings is open: Settings, Hide, Quit, and Close Window.
    private static func mainMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let app = NSMenu(title: "MenuStack")
        app.addItem(withTitle: "Hide MenuStack", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit MenuStack", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = app
        main.addItem(appItem)
        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = window
        main.addItem(windowItem)
        return main
    }
}

/// The Settings window's identity, so sheets (the Open panel) can attach to it.
enum SettingsWindow {
    static let identifier = NSUserInterfaceItemIdentifier("MenuStackSettings")
}

/// The menu bar icon: a line (the menu bar) with a dropdown chevron under it. Drawn in code as a template image.
enum StatusIcon {
    /// `open`: the arrow points up, shown while the list or an app's menu is open.
    static func image(open: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()
            NSBezierPath(roundedRect: NSRect(x: 2, y: 3, width: 14, height: 2.2), xRadius: 1.1, yRadius: 1.1).fill()
            let chevron = NSBezierPath()
            let (outer, tip) = open ? (13.4, 8.6) : (8.6, 13.4)
            chevron.move(to: NSPoint(x: 4.2, y: outer))
            chevron.line(to: NSPoint(x: 9, y: tip))
            chevron.line(to: NSPoint(x: 13.8, y: outer))
            chevron.lineWidth = 2.2
            chevron.lineCapStyle = .round
            chevron.lineJoinStyle = .round
            chevron.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "MenuStack"
        return image
    }
}

extension StatusIcon {
    /// An app's icon drawn at menu bar size, shown in MenuStack's place while that app's menu is open.
    @MainActor
    static func appIcon(path: String?, pid: pid_t) -> NSImage {
        let source = IconCache.icon(path: path, pid: pid)
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            source.draw(in: rect.insetBy(dx: 0.5, dy: 0.5), from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "MenuStack"
        return image
    }
}

let app = NSApplication.shared
#if SNAPSHOT
Snapshot.run()
exit(0)
#endif
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
