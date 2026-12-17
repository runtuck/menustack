// Reading and pressing menu bar items over Accessibility, and watching for the menus they open.

import AppKit
import ApplicationServices

/// A running app, captured on the main thread so the scan can run in the background.
struct AppSnapshot: Sendable {
    let pid: pid_t
    let identity: AppIdentity
    let name: String
    let bundlePath: String?
}

/// One status item an app shows (or would show) in the menu bar.
struct MenuBarItem: Sendable, Identifiable {
    let id: String          // "<pid>:<index>"
    let pid: pid_t
    let index: Int
    let app: AppIdentity
    let appName: String     // display name, the outer app's for helpers
    let iconPath: String?   // bundle whose icon to show
    let detail: String?
    let frame: CGRect?
    let element: AXRef
}

enum MenuBarReader {
    /// Processes whose items are system controls (Wi-Fi, Sound, clock …). Out of scope for v1.
    static let systemOwners: Set<String> = [
        "com.apple.controlcenter", "com.apple.systemuiserver", "com.apple.Spotlight",
        "com.apple.TextInputMenuAgent", "com.apple.notificationcenterui", "com.apple.WindowManager",
    ]

    @MainActor
    static func snapshotApps() -> [AppSnapshot] {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.processIdentifier != me, app.processIdentifier > 0, !app.isTerminated else { return nil }
            if let id = app.bundleIdentifier, systemOwners.contains(id) { return nil }
            let bundlePath = app.bundleURL?.path
            let name: String
            if let path = bundlePath, let outer = AppNaming.outerAppPath(ofBundlePath: path) {
                name = FileManager.default.displayName(atPath: outer).replacingOccurrences(of: ".app", with: "")
            } else {
                name = app.localizedName ?? AppNaming.cleanName(app.executableURL?.lastPathComponent ?? "App")
            }
            return AppSnapshot(
                pid: app.processIdentifier,
                identity: AppIdentity(bundleID: app.bundleIdentifier, executablePath: app.executableURL?.path),
                name: name,
                bundlePath: bundlePath.map { AppNaming.outerAppPath(ofBundlePath: $0) ?? $0 }
            )
        }
    }

    /// Reads every app's extras menu bar. Runs off the main thread; apps that do not answer within a short
    /// timeout are skipped.
    static func scan(_ apps: [AppSnapshot]) -> [MenuBarItem] {
        let results = Locked<[[MenuBarItem]]>(Array(repeating: [], count: apps.count))
        DispatchQueue.concurrentPerform(iterations: apps.count) { i in
            let items = items(of: apps[i])
            results.mutate { $0[i] = items }
        }
        return results.value.flatMap { $0 }
    }

    static func items(of app: AppSnapshot) -> [MenuBarItem] {
        let axApp = AXUIElementCreateApplication(app.pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)
        guard let bar: AXUIElement = copy(axApp, "AXExtrasMenuBar"),
              let children: [AXUIElement] = copy(bar, kAXChildrenAttribute) else { return [] }
        // A sane cap: no real app shows more than a handful of items.
        return children.prefix(64).enumerated().compactMap { index, child in
            AXUIElementSetMessagingTimeout(child, 0.25)
            let role: String? = copy(child, kAXRoleAttribute)
            guard role == nil || role == kAXMenuBarItemRole else { return nil }
            let title: String? = copy(child, kAXTitleAttribute)
            let desc: String? = copy(child, kAXDescriptionAttribute)
            let help: String? = copy(child, kAXHelpAttribute)
            return MenuBarItem(
                id: "\(app.pid):\(index)", pid: app.pid, index: index, app: app.identity,
                appName: app.name, iconPath: app.bundlePath,
                detail: AppNaming.detail(appName: app.name, title: title, description: desc, help: help),
                frame: frame(of: child), element: AXRef(element: child))
        }
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        guard let posValue: AXValue = copy(element, kAXPositionAttribute),
              let sizeValue: AXValue = copy(element, kAXSizeAttribute) else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(posValue, .cgPoint, &pos), AXValueGetValue(sizeValue, .cgSize, &size) else { return nil }
        return CGRect(origin: pos, size: size)
    }

    static func copy<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value else { return nil }
        return value as? T
    }

    /// Presses an item: its primary action (menu or popover), or its secondary menu. Returns true if the press
    /// was delivered. An app that runs its menu before answering makes the call time out (cannot complete)
    /// even though the menu opened, so that counts as delivered; the caller checks what actually opened.
    @discardableResult
    static func press(_ ref: AXRef, secondary: Bool) -> Bool {
        func delivered(_ e: AXError) -> Bool { e == .success || e == .cannotComplete }
        let action = secondary ? kAXShowMenuAction : kAXPressAction
        let result = AXUIElementPerformAction(ref.element, action as CFString)
        if delivered(result) { return true }
        if secondary { return delivered(AXUIElementPerformAction(ref.element, kAXPressAction as CFString)) }
        return false
    }

    /// True if a frame (screen coordinates, top-left origin) sits on some display's menu bar. Hidden items are
    /// parked just off screen, which this rules out.
    @MainActor
    static func isOnMenuBar(_ frame: CGRect) -> Bool {
        guard frame.width > 0, let primary = NSScreen.screens.first else { return false }
        // The whole item must sit inside one screen's menu bar: a parked item can hang just over an edge.
        return NSScreen.screens.contains { screen in
            let f = screen.frame
            let top = primary.frame.maxY - f.maxY
            let barHeight = max(NSStatusBar.system.thickness, screen.safeAreaInsets.top, 24) + 2
            return frame.minX >= f.minX - 0.5 && frame.maxX <= f.maxX + 0.5
                && frame.minY >= top - 0.5 && frame.maxY <= top + barHeight
        }
    }

    /// A real click at a point (screen coordinates, top-left origin); the pointer is put back afterwards.
    static func click(at point: CGPoint, secondary: Bool) {
        let source = CGEventSource(stateID: .hidSystemState)
        let back = CGEvent(source: nil)?.location
        let (down, up, button): (CGEventType, CGEventType, CGMouseButton) = secondary
            ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
        CGEvent(mouseEventSource: source, mouseType: down, mouseCursorPosition: point, mouseButton: button)?.post(tap: .cghidEventTap)
        usleep(30_000)
        CGEvent(mouseEventSource: source, mouseType: up, mouseCursorPosition: point, mouseButton: button)?.post(tap: .cghidEventTap)
        if let back { CGWarpMouseCursorPosition(back) }
    }

    static func isTrusted(prompt: Bool) -> Bool {
        if prompt {
            let key = "AXTrustedCheckOptionPrompt" as CFString
            return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }
        return AXIsProcessTrusted()
    }
}

/// Windows of other apps, read from the window list (owner, level and bounds need no permission).
enum WindowWatch {
    struct Info: Hashable, Sendable {
        let id: CGWindowID
        let pid: pid_t
        let layer: Int
        let bounds: CGRect
    }

    static func windows(of pids: Set<pid_t>) -> [Info] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return list.compactMap { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let layer = w[kCGWindowLayer as String] as? Int,
                  let boundsDict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else { return nil }
            let alpha = w[kCGWindowAlpha as String] as? Double ?? 1
            // Invisible helper overlays are not anything an item opened.
            guard alpha >= 0.05, bounds.width >= 4, bounds.height >= 4 else { return nil }
            return Info(id: id, pid: pid, layer: layer, bounds: bounds)
        }
    }

    /// Windows that appeared since `before` and look like a menu, popover or panel (above normal level).
    static func newPanels(of pids: Set<pid_t>, since before: Set<CGWindowID>) -> [Info] {
        windows(of: pids).filter { !before.contains($0.id) && $0.layer > 0 }
    }

    static func newWindows(of pids: Set<pid_t>, since before: Set<CGWindowID>) -> [Info] {
        windows(of: pids).filter { !before.contains($0.id) }
    }
}

/// A tiny lock-protected box for collecting results from concurrent work.
final class Locked<T>: @unchecked Sendable {
    private var _value: T
    private let lock = NSLock()
    init(_ value: T) { _value = value }
    var value: T { lock.lock(); defer { lock.unlock() }; return _value }
    func mutate(_ body: (inout T) -> Void) { lock.lock(); body(&_value); lock.unlock() }
}

/// Optional local log of how items were opened, for troubleshooting. Off unless turned on with
/// `defaults write io.github.runtuck.menustack openLog -bool true`; written to ~/Library/Logs/MenuStack.log.
enum OpenLog {
    static func note(_ text: @autoclosure () -> String) {
        guard UserDefaults.standard.bool(forKey: "openLog") else { return }
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/MenuStack.log")
        let line = "\(Date().formatted(.iso8601)) \(text())\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}
