// Opening another app's menu bar item inside MenuStack's dropdown.
//
// A menu (NSMenu) is read through Accessibility and shown as a normal Mac menu in place of MenuStack's list;
// picking an entry presses the matching entry of the app's real menu. A popover or panel cannot be copied, so it is moved
// under the MenuStack icon after it opens, where the app allows that.

import AppKit
import ApplicationServices

enum MenuMirror {
    /// The item's menu, if Accessibility exposes one (always while it is open; often before, for static menus).
    static func menu(of item: AXUIElement) -> AXUIElement? {
        guard let children: [AXUIElement] = MenuBarReader.copy(item, kAXChildrenAttribute) else { return nil }
        return children.first { (MenuBarReader.copy($0, kAXRoleAttribute) as String?) == kAXMenuRole }
    }

    /// The entries of an app's menu, read over Accessibility, or nil if too little of it can be shown
    /// (custom views, empty menus).
    static func read(_ menu: AXUIElement, path: [Int] = [], depth: Int = 0,
                     deadline: Date = Date().addingTimeInterval(1)) -> [MenuEntry]? {
        AXUIElementSetMessagingTimeout(menu, 0.25)
        guard depth < 5, let children: [AXUIElement] = MenuBarReader.copy(menu, kAXChildrenAttribute) else { return nil }
        var result: [MenuEntry] = []
        var copied = 0, uncopyable = 0, customViews = 0
        for (index, child) in children.prefix(200).enumerated() {
            // A slow app: give up and let the caller open the real menu instead.
            if Date() > deadline { return nil }
            AXUIElementSetMessagingTimeout(child, 0.25)
            guard (MenuBarReader.copy(child, kAXRoleAttribute) as String?) == kAXMenuItemRole else { uncopyable += 1; continue }
            let title = (MenuBarReader.copy(child, kAXTitleAttribute) as String?) ?? ""
            let enabled = (MenuBarReader.copy(child, kAXEnabledAttribute) as Bool?) ?? true
            let sub = Self.menu(of: child)
            if title.isEmpty && sub == nil {
                // A row the app draws itself shows up as an untitled item holding a group or control.
                if let kids: [AXUIElement] = MenuBarReader.copy(child, kAXChildrenAttribute), !kids.isEmpty { customViews += 1 }
                if enabled { uncopyable += 1 }
                else { result.append(.separator(path: path + [index])) }
                continue
            }
            let mark = (MenuBarReader.copy(child, "AXMenuItemMarkChar") as String?) ?? ""
            let key: String? = MenuBarReader.copy(child, "AXMenuItemCmdChar")
            let mods = (MenuBarReader.copy(child, "AXMenuItemCmdModifiers") as Int?) ?? 0
            var children: [MenuEntry]?
            if let sub {
                // A submenu that can't be read would turn into an entry that does nothing.
                guard let read = read(sub, path: path + [index], depth: depth + 1, deadline: deadline) else {
                    if Date() > deadline { return nil }
                    uncopyable += 1; continue
                }
                children = read
            }
            result.append(MenuEntry(path: path + [index], title: title, enabled: enabled, checked: !mark.isEmpty,
                                    keyChar: key, keyModifiers: mods, children: children, element: AXRef(element: child)))
            copied += 1
        }
        guard MenuCopy.canCopy(copied: copied, uncopyable: uncopyable, customViews: customViews) else { return nil }
        return MenuEntry.tidy(result)
    }

    /// Presses the entry at `path` in an open menu.
    static func press(path: [Int], in menu: AXUIElement) -> Bool {
        var current = menu
        for (depth, index) in path.enumerated() {
            guard let children: [AXUIElement] = MenuBarReader.copy(current, kAXChildrenAttribute),
                  children.indices.contains(index) else { return false }
            let entry = children[index]
            if depth == path.count - 1 {
                return AXUIElementPerformAction(entry, kAXPressAction as CFString) == .success
            }
            guard let sub = Self.menu(of: entry) else { return false }
            current = sub
        }
        return false
    }

    static func cancel(_ menu: AXUIElement) {
        AXUIElementPerformAction(menu, kAXCancelAction as CFString)
    }

    /// Moves a window another app opened (a popover or panel) so its top left sits under `anchor`.
    /// `anchor` is in Cocoa screen coordinates. Returns false if the app does not allow it.
    @discardableResult
    static func move(_ window: WindowWatch.Info, under anchor: NSRect) -> Bool {
        guard let primary = NSScreen.screens.first,
              let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) else { return false }
        let axApp = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)
        guard let windows: [AXUIElement] = MenuBarReader.copy(axApp, kAXWindowsAttribute) else { return false }
        let match = windows.first { w in
            guard let f = MenuBarReader.frame(of: w) else { return false }
            return abs(f.minX - window.bounds.minX) < 3 && abs(f.minY - window.bounds.minY) < 3
                && abs(f.width - window.bounds.width) < 3
        }
        guard let match else { return false }
        // Accessibility uses top-left origin coordinates on the primary screen.
        let visibleRight = screen.visibleFrame.maxX - 6
        var x = anchor.midX - window.bounds.width / 2
        x = max(screen.frame.minX + 6, min(x, visibleRight - window.bounds.width))
        var point = CGPoint(x: x, y: primary.frame.maxY - anchor.minY + 4)
        guard let value = AXValueCreate(.cgPoint, &point) else { return false }
        guard AXUIElementSetAttributeValue(match, kAXPositionAttribute as CFString, value) == .success else { return false }
        if let f = MenuBarReader.frame(of: match) { return abs(f.minX - x) < 4 }
        return true
    }
}

extension MenuMirror {
    /// A normal Mac menu built from read entries. Picking an entry records it in `picker`.
    @MainActor
    static func build(_ entries: [MenuEntry], picker: MirrorPicker) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in entries {
            if entry.isSeparator { menu.addItem(.separator()); continue }
            let item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
            item.isEnabled = entry.enabled
            item.state = entry.checked ? .on : .off
            if let key = entry.keyChar {
                let mods = entry.keyModifiers
                var flags: NSEvent.ModifierFlags = mods & 8 == 0 ? [.command] : []
                if mods & 1 != 0 { flags.insert(.shift) }
                if mods & 2 != 0 { flags.insert(.option) }
                if mods & 4 != 0 { flags.insert(.control) }
                item.keyEquivalent = key.lowercased()
                item.keyEquivalentModifierMask = flags
            }
            if let children = entry.children {
                item.submenu = build(children, picker: picker)
            } else {
                item.target = picker
                item.action = #selector(MirrorPicker.pick(_:))
                item.representedObject = MirrorPicker.Choice(entry)
            }
            menu.addItem(item)
        }
        return menu
    }
}

/// Receives the entry picked in a copied menu.
@MainActor
final class MirrorPicker: NSObject {
    final class Choice: NSObject {
        let element: AXRef?
        let path: [Int]
        init(_ entry: MenuEntry) { element = entry.element; path = entry.path }
    }

    private(set) var picked: Choice?

    @objc func pick(_ sender: NSMenuItem) { picked = sender.representedObject as? Choice }
}
