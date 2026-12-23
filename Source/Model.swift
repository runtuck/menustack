// App state: which apps are hidden, the rows the list shows, and opening an item.

import AppKit
import Observation

/// One row of the drop-down list.
struct Row: Identifiable, Equatable {
    let id: String
    let appName: String
    let detail: String?
    let iconPath: String?
    let pid: pid_t
    let identity: AppIdentity
    let isHidden: Bool
    let item: MenuBarItem?   // nil when the app's item could not be read while hidden

    static func == (a: Row, b: Row) -> Bool {
        a.id == b.id && a.appName == b.appName && a.detail == b.detail && a.isHidden == b.isHidden && a.iconPath == b.iconPath
    }

    var listRow: ListRow { ListRow(id: id, appName: appName, detail: detail) }

    /// Identifies the row across relaunches for the user's own order: the app, plus which of its items.
    var orderKey: String {
        let app = identity.bundleID ?? identity.executablePath ?? appName
        if let index = item?.index, index > 0 { return "\(app)#\(index)" }
        return app
    }
}

/// One app in Settings' list of apps that can be hidden.
struct HideChoice: Identifiable, Equatable {
    let id: String            // entry key(s) joined
    let name: String
    let iconPath: String?
    let keys: [String]        // allow-list entry keys that switch this app
    let isHidden: Bool
    let isRunning: Bool
}

@MainActor @Observable
final class Model {
    // Permissions
    private(set) var axTrusted = MenuBarReader.isTrusted(prompt: false)
    private(set) var listAccess = false
    private(set) var listReadable = false   // access, and the list parsed

    // Contents
    private(set) var rows: [Row] = []
    private(set) var choices: [HideChoice] = []
    private(set) var lastScan: Date?
    private(set) var notice: String?

    // Preferences
    var showVisibleItems: Bool {
        didSet { UserDefaults.standard.set(showVisibleItems, forKey: "showVisibleItems"); rebuildRows() }
    }

    private(set) var hiddenKeys: Set<String> {
        didSet { UserDefaults.standard.set(Array(hiddenKeys).sorted(), forKey: "hiddenApps") }
    }
    /// Entries MenuStack itself switched off, so quitting turns back on exactly those.
    private var switchedOff: Set<String> {
        didSet { UserDefaults.standard.set(Array(switchedOff).sorted(), forKey: "switchedOffByMenuStack") }
    }
    /// Entries that were off and are switched on for a moment to open an item. Persisted so a crash mid-open
    /// switches them off again at the next launch.
    private var temporarilyShown: Set<String> {
        didSet { UserDefaults.standard.set(Array(temporarilyShown).sorted(), forKey: "temporarilyShown") }
    }
    @ObservationIgnored private var temporaryOwner: [String: UUID] = [:]

    let store = AllowListStore()
    private var items: [MenuBarItem] = []
    private var apps: [AppSnapshot] = []
    private var scanning = false
    private var rescanQueued = false
    @ObservationIgnored private var pollTimer: Timer?
    @ObservationIgnored private var isDemo = false

    /// The list order the user arranged with Command-drag; empty means the default (by name).
    private var savedOrder: [String] = UserDefaults.standard.stringArray(forKey: "rowOrder") ?? [] {
        didSet { UserDefaults.standard.set(savedOrder, forKey: "rowOrder") }
    }
    var hasCustomOrder: Bool { !savedOrder.isEmpty }

    init() {
        let d = UserDefaults.standard
        showVisibleItems = d.bool(forKey: "showVisibleItems")
        hiddenKeys = Set((d.stringArray(forKey: "hiddenApps") ?? []).filter { AppRef(key: $0) != nil })
        switchedOff = Set((d.stringArray(forKey: "switchedOffByMenuStack") ?? []).filter { AppRef(key: $0) != nil })
        temporarilyShown = Set((d.stringArray(forKey: "temporarilyShown") ?? []).filter { AppRef(key: $0) != nil })
        listAccess = store.hasAccess

        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Give a new app a moment to add its item and the system a moment to list it.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self?.refresh() }
                }
            }
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPermissions(); self?.enforce() }
        }
        refresh()
    }

    #if SNAPSHOT
    /// Demo state for screenshots and the release video (snapshot builds only, never shipped).
    init(demoRows: [Row], demoChoices: [HideChoice], showVisible: Bool = false, setUp: Bool = true) {
        showVisibleItems = showVisible
        hiddenKeys = []
        switchedOff = []
        temporarilyShown = []
        axTrusted = setUp
        listAccess = setUp
        listReadable = setUp
        rows = demoRows
        choices = demoChoices
        isDemo = true
    }
    #endif

    // MARK: Permissions

    func checkPermissions() {
        if isDemo { return }
        let wasTrusted = axTrusted, hadAccess = listAccess
        axTrusted = MenuBarReader.isTrusted(prompt: false)
        listAccess = store.hasAccess
        if axTrusted != wasTrusted || listAccess != hadAccess { refresh() }
    }

    func requestAccessibility() {
        _ = MenuBarReader.isTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func requestListAccess() {
        let settings = NSApp.windows.first { $0.identifier == SettingsWindow.identifier && $0.isVisible }
        store.requestAccess(attachedTo: settings) { [weak self] granted in
            guard let self else { return }
            listAccess = granted
            if !granted { notice = "MenuStack still can’t open the menu bar list. Pick the file named group.com.apple.controlcenter.plist." }
            else { notice = nil }
            refresh()
        }
    }

    // MARK: Scanning

    /// Reads the allow list now and every app's items in the background, then rebuilds the rows.
    func refresh() {
        if isDemo { return }
        axTrusted = MenuBarReader.isTrusted(prompt: false)
        listAccess = store.hasAccess
        enforce()
        guard axTrusted else { items = []; rebuildRows(); return }
        if scanning { rescanQueued = true; return }
        scanning = true
        let snapshot = MenuBarReader.snapshotApps()
        apps = snapshot
        Task.detached(priority: .userInitiated) {
            let found = MenuBarReader.scan(snapshot)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.items = found
                self.lastScan = Date()
                self.scanning = false
                self.rebuildChoices()
                self.rebuildRows()
                if self.rescanQueued { self.rescanQueued = false; self.refresh() }
            }
        }
    }

    private var currentList: AllowList?

    // MARK: Writing the list

    /// Sets each key's entries to the given value on a freshly read list, writes it, reads it back and returns
    /// the keys whose entries now hold that value. Reading right before writing keeps the window in which a
    /// change by the system or System Settings could be lost as small as possible.
    @discardableResult
    private func apply(_ changes: [String: Bool]) -> Set<String> {
        guard !changes.isEmpty, listAccess, var list = store.read() else { return [] }
        var changed = false
        for (key, allowed) in changes {
            guard let ref = AppRef(key: key) else { continue }
            if list.setAllowed(allowed, at: list.entryIndices(forKey: ref)) { changed = true }
        }
        if changed { store.write(list) }
        guard let check = store.read() else { return [] }
        currentList = check
        var confirmed = Set<String>()
        for (key, allowed) in changes {
            guard let ref = AppRef(key: key) else { continue }
            // A key with no entry left (the app was removed from the list) counts as done.
            let state = check.isAllowed(key: ref)
            if state == nil || state == allowed { confirmed.insert(key) }
        }
        return confirmed
    }

    /// Brings the list in line with MenuStack's state:
    /// - apps the user hides in MenuStack are switched off (also when the system re-creates their entry);
    /// - an app MenuStack switched off that was switched back on in System Settings is let go;
    /// - entries MenuStack switched off but no longer hides (a Restore that could not be written) are switched on;
    /// - entries shown for a moment to open an item, left over from a crash, are switched off again.
    func enforce() {
        if isDemo { return }
        guard listAccess, let list = store.read() else {
            listReadable = false; currentList = nil; rebuildChoices(); return
        }
        listReadable = true
        currentList = list
        var changes: [String: Bool] = [:]
        // MenuStack's own icon always stays in the menu bar, whoever switched it off.
        let own = list.ownEntries(Self.me)
        hiddenKeys.subtract(own.keys)
        switchedOff.subtract(own.keys)
        for key in own.switchedOff { changes[key] = true }
        var hiding = Set<String>()
        let opening = Set(temporaryOwner.keys)
        for key in temporarilyShown where !opening.contains(key) { changes[key] = false }
        for key in hiddenKeys where !temporarilyShown.contains(key) {
            guard let ref = AppRef(key: key), let allowed = list.isAllowed(key: ref) else { continue }
            guard allowed else { continue }
            if switchedOff.contains(key) {
                // Switched back on outside MenuStack (System Settings): respect that.
                hiddenKeys.remove(key); switchedOff.remove(key)
            } else {
                changes[key] = false
                hiding.insert(key)
            }
        }
        for key in switchedOff where !hiddenKeys.contains(key) && !temporarilyShown.contains(key) {
            changes[key] = true
        }
        if !changes.isEmpty {
            let done = apply(changes)
            for (key, allowed) in changes where done.contains(key) {
                if temporarilyShown.contains(key) && !opening.contains(key) { temporarilyShown.remove(key) }
                if allowed { switchedOff.remove(key) }
                else if hiding.contains(key) { switchedOff.insert(key) }
            }
        }
        rebuildChoices()
    }

    /// Turns back on every entry MenuStack switched off. Used on quit (keeping the choices) and by Restore All
    /// Icons (forgetting them). Returns false if the list could not be written; nothing is forgotten then.
    @discardableResult
    func restoreAll(forget: Bool) -> Bool {
        openTask?.cancel()
        temporaryOwner = [:]
        var changes: [String: Bool] = [:]
        for key in switchedOff { changes[key] = true }
        for key in temporarilyShown where !switchedOff.contains(key) { changes[key] = false } // were off before
        let done = changes.isEmpty ? [] : apply(changes)
        switchedOff.subtract(done.filter { changes[$0] == true })
        temporarilyShown.subtract(done)
        let ok = done.count == changes.count
        // Anything that could not be switched on stays in switchedOff, and enforce() keeps trying.
        if forget { hiddenKeys = [] }
        if !ok {
            notice = "MenuStack couldn’t switch every icon back on. Turn them on in System Settings › Menu Bar, or allow the menu bar list again."
        }
        rebuildChoices()
        rebuildRows()
        return ok
    }

    // MARK: Hiding choices

    /// This copy of MenuStack, as the allow list names apps.
    static let me = AppIdentity(bundleID: Bundle.main.bundleIdentifier, executablePath: Bundle.main.executablePath)

    func setHidden(_ choice: HideChoice, _ hide: Bool) {
        if hide {
            hiddenKeys.formUnion(choice.keys)
            enforce()
        } else {
            hiddenKeys.subtract(choice.keys)
            // The user asked to see it: switch every entry of this app on, whoever switched it off.
            let done = apply(Dictionary(uniqueKeysWithValues: choice.keys.map { ($0, true) }))
            switchedOff.subtract(done)
            if done.count < choice.keys.count {
                notice = "MenuStack couldn’t switch \(choice.name) back on. Use System Settings › Menu Bar."
            }
            rebuildChoices()
        }
        rebuildRows()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refresh() }
    }

    private func entryKeys(for identity: AppIdentity, in list: AllowList) -> [String] {
        Array(Set(list.entryIndices(for: identity).compactMap { list.entry(at: $0)?.key.key })).sorted()
    }

    private func isHidden(_ identity: AppIdentity) -> Bool {
        guard let list = currentList else { return false }
        return list.isAllowed(identity) == false
    }

    private func rebuildChoices() {
        guard let list = currentList, listReadable else { if !choices.isEmpty { choices = [] }; return }
        var result: [String: HideChoice] = [:]
        var seenKeys = Set<String>()
        let pidsWithItems = Set(items.map(\.pid))
        for app in apps {
            let keys = entryKeys(for: app.identity, in: list)
            guard !keys.isEmpty, pidsWithItems.contains(app.pid) || keys.contains(where: hiddenKeys.contains) else { continue }
            let id = keys.joined(separator: "|")
            if result[id] != nil { continue }
            seenKeys.formUnion(keys)
            // Shown as hidden when its icon is out of the menu bar, whoever switched it off.
            let hidden = keys.allSatisfy { AppRef(key: $0).flatMap(list.isAllowed(key:)) == false }
            result[id] = HideChoice(id: id, name: app.name, iconPath: app.bundlePath, keys: keys, isHidden: hidden, isRunning: true)
        }
        // Hidden apps that are not running.
        for key in hiddenKeys where !seenKeys.contains(key) {
            guard let ref = AppRef(key: key) else { continue }
            let (name, path) = Self.describe(ref)
            result[key] = HideChoice(id: key, name: name, iconPath: path, keys: [key], isHidden: true, isRunning: false)
        }
        let sorted = result.values.sorted {
            let c = $0.name.localizedCaseInsensitiveCompare($1.name)
            return c != .orderedSame ? c == .orderedAscending : $0.id < $1.id
        }
        if sorted != choices { choices = sorted }
    }

    static func describe(_ ref: AppRef) -> (String, String?) {
        switch ref {
        case .bundle(let id):
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                let path = AppNaming.outerAppPath(ofBundlePath: url.path) ?? url.path
                return (FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: ""), path)
            }
            return (id, nil)
        case .binary(let path):
            let bundle = path.components(separatedBy: "/Contents/MacOS/").first.flatMap { $0.hasSuffix(".app") ? $0 : nil }
            let name = AppNaming.cleanName(URL(fileURLWithPath: bundle ?? path).lastPathComponent)
            return (name, bundle)
        }
    }

    // MARK: Rows

    func rebuildRows() {
        if isDemo { return }
        var result: [Row] = []
        var pidsWithItems = Set<pid_t>()
        for item in items {
            pidsWithItems.insert(item.pid)
            let hidden = isHidden(item.app)
            guard hidden || showVisibleItems || !listReadable else { continue }
            result.append(Row(id: item.id, appName: item.appName, detail: item.detail, iconPath: item.iconPath,
                              pid: item.pid, identity: item.app, isHidden: hidden, item: item))
        }
        // Hidden apps whose item could not be read while hidden still get a row.
        if let list = currentList {
            for app in apps where !pidsWithItems.contains(app.pid) {
                guard list.isAllowed(app.identity) == false,
                      entryKeys(for: app.identity, in: list).contains(where: hiddenKeys.contains) else { continue }
                result.append(Row(id: "\(app.pid):app", appName: app.name, detail: nil, iconPath: app.bundlePath,
                                  pid: app.pid, identity: app.identity, isHidden: true, item: nil))
            }
        }
        // Default: hidden first, then by name; one app's items stay in their menu bar order.
        result.sort {
            if $0.isHidden != $1.isHidden { return $0.isHidden }
            let c = $0.appName.localizedCaseInsensitiveCompare($1.appName)
            if c != .orderedSame { return c == .orderedAscending }
            return $0.id.localizedStandardCompare($1.id) == .orderedAscending
        }
        // Then the user's own order, within each section.
        let ordered = result.filter(\.isHidden) + result.filter { !$0.isHidden }
        var byKey: [String: [Row]] = [:]
        for row in ordered { byKey[row.orderKey, default: []].append(row) }
        func arrange(_ rows: [Row]) -> [Row] {
            var seen = Set<String>()
            let keys = rows.map(\.orderKey).filter { seen.insert($0).inserted }
            return RowOrder.apply(keys, saved: savedOrder).flatMap { key in rows.filter { $0.orderKey == key } }
        }
        result = arrange(ordered.filter(\.isHidden)) + arrange(ordered.filter { !$0.isHidden })
        if result != rows { rows = result }
    }

    /// Moves a row to another place in its section (hidden or still in the menu bar) and remembers the order.
    func moveRow(_ id: String, to index: Int) {
        guard let from = rows.firstIndex(where: { $0.id == id }) else { return }
        let section = rows.indices.filter { rows[$0].isHidden == rows[from].isHidden }
        guard let lo = section.first, let hi = section.last else { return }
        let keys = RowOrder.move(rows.map(\.orderKey), from: from, to: index, within: lo...hi)
        savedOrder = RowOrder.merge(displayed: keys, saved: savedOrder)
        rebuildRows()
    }

    func resetOrder() {
        savedOrder = []
        rebuildRows()
    }

    // MARK: Opening

    @ObservationIgnored private var openTask: Task<Void, Never>?

    /// MenuStack's icon on screen, in Cocoa coordinates.
    @ObservationIgnored var anchorRect: (() -> NSRect?)?
    /// Shows a menu from MenuStack's icon and returns when it closes.
    @ObservationIgnored var showMenu: ((NSMenu) -> Void)?

    /// An item shown for a moment so it can be opened; switched off again by `endTemporary`.
    struct Temporary { let keys: [String]; let token: UUID }

    enum Prepared {
        /// The app's menu, read and ready to show in place of the list.
        case menu([MenuEntry], item: AXRef, secondary: Bool, temporary: Temporary?)
        /// Something that can't be copied (a popover, a panel, a custom menu) opened by itself.
        case opened
        case nothing
    }

    /// Reads a row's menu so it can replace the list, without opening the app's real menu when possible.
    /// Popovers and menus that can't be copied are opened as the app shows them, moved under MenuStack's icon.
    func prepareOpen(_ row: Row, secondary: Bool) async -> Prepared {
        clearNotice()
        let pids = relatedPIDs(for: row)
        OpenLog.note("open \(row.appName) hidden=\(row.isHidden) item=\(row.item.map { "\($0.frame ?? .zero)" } ?? "none") secondary=\(secondary)")
        if let item = row.item {
            // A hidden item sits parked off screen. An app that places its own panel under its icon would put it
            // there too, squeezed against the screen edge (an empty sliver once moved). So while parked, a panel
            // that opens is closed again and the item is shown for a moment instead, as the app expects.
            let parked = row.isHidden && !(item.frame.map(MenuBarReader.isOnMenuBar) ?? false)
            let result = await read(item.element, pids: pids, secondary: secondary, movePanels: !parked)
            OpenLog.note("  direct: \(result)")
            switch result {
            case .menu(let entries): return .menu(entries, item: item.element, secondary: secondary, temporary: nil)
            case .opened: return .opened
            case .realMenu:
                OpenLog.note("  menu can't be copied; opening by showing")
                return await openByShowing(row, secondary: secondary, pids: pids)
            case .panel(let windows):
                if await closePanels(windows, of: item.element, pids: pids, secondary: secondary) {
                    OpenLog.note("  closed the parked panel; opening by showing")
                    return await openByShowing(row, secondary: secondary, pids: pids)
                }
                // It wouldn't close: better where the user can see it than off screen.
                if let anchor = anchorRect?() {
                    for p in WindowWatch.newPanels(of: pids, since: []) where windows.contains(p.id) { MenuMirror.move(p, under: anchor) }
                }
                return .opened
            case .nothing: break
            }
        }
        if row.isHidden { return await openByShowing(row, secondary: secondary, pids: pids) }
        notice = "\(row.appName) didn’t open its menu. Try again, or open \(row.appName) itself."
        return .nothing
    }

    private enum ReadResult: CustomStringConvertible {
        case menu([MenuEntry]), opened, nothing
        /// Panels opened and left where the app put them (`movePanels` was false).
        case panel(Set<CGWindowID>)
        /// A menu that can't be copied opened from a parked icon, and was closed again.
        case realMenu
        var description: String {
            switch self {
            case .menu(let e): "menu(\(e.count) entries)"
            case .panel(let w): "panel(\(w.count))"
            case .realMenu: "real menu"
            case .opened: "opened"
            case .nothing: "nothing"
            }
        }
    }

    /// Opens or reads an item. `clickAt` (screen coordinates, top-left origin) is where the item is drawn in the
    /// menu bar; if Accessibility can't open it, a real click there is the last resort.
    private func read(_ item: AXRef, pids: Set<pid_t>, secondary: Bool, clickAt: CGPoint? = nil,
                      movePanels: Bool = true) async -> ReadResult {
        // Accessibility calls wait on the other app, so they run off the main thread.
        // A menu Accessibility can read while closed is copied without opening the real one at all.
        if !secondary, let entries = await Task.detached(operation: {
            MenuMirror.menu(of: item.element).flatMap { MenuMirror.read($0) }
        }).value, !MenuEntry.isBlank(entries) {
            return .menu(entries)
        }
        var frontBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var before = Set(WindowWatch.windows(of: pids).map(\.id))
        if await Task.detached(operation: { MenuBarReader.press(item, secondary: secondary) }).value {
            let result = await watch(item, pids: pids, before: before, frontBefore: frontBefore, movePanels: movePanels)
            if case .nothing = result {} else { return result }
        }
        guard clickAt != nil else { return .nothing }
        // Some items (SwiftUI and web-based ones) only open on a real click. Click only when nothing opened late
        // (a click would close it again), and only where the item is right now, so the click can't land on
        // another app's icon.
        let late = await Task.detached(operation: { MenuMirror.menu(of: item.element) != nil }).value
        if late || NSWorkspace.shared.frontmostApplication?.processIdentifier != frontBefore
            || !Set(WindowWatch.windows(of: pids).map(\.id)).subtracting(before).isEmpty {
            OpenLog.note("  skipped the click: something opened late")
            return .opened
        }
        guard let now = await Task.detached(operation: { MenuBarReader.frame(of: item.element) }).value,
              MenuBarReader.isOnMenuBar(now) else { return .nothing }
        let point = CGPoint(x: now.midX, y: now.midY)
        frontBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier
        before = Set(WindowWatch.windows(of: pids).map(\.id))
        await Task.detached(operation: { MenuBarReader.click(at: point, secondary: secondary) }).value
        return await watch(item, pids: pids, before: before, frontBefore: frontBefore, movePanels: movePanels)
    }

    /// Waits up to about 0.8 s for what an item opened: a menu is read and closed again at once (so its copy
    /// can take the list's place), a popover or panel is moved under MenuStack's icon.
    private func watch(_ item: AXRef, pids: Set<pid_t>, before: Set<CGWindowID>, frontBefore: pid_t?,
                       movePanels: Bool = true) async -> ReadResult {
        for _ in 0..<20 {
            let found: (open: Bool, entries: [MenuEntry]?) = await Task.detached(operation: {
                guard let menu = MenuMirror.menu(of: item.element) else { return (false, nil) }
                // A copy with nothing in it would be an empty menu: leave the real one open instead.
                guard let entries = MenuMirror.read(menu), !MenuEntry.isBlank(entries) else { return (true, nil) }
                MenuMirror.cancel(menu)
                // Let the real menu finish closing before the copy opens.
                for _ in 0..<10 where MenuMirror.menu(of: item.element) != nil { usleep(10_000) }
                return (true, entries)
            }).value
            if found.open {
                if let entries = found.entries { return .menu(entries) }
                // A menu that can't be copied opened from an icon parked off screen: it would hang at the screen's
                // edge, cut off. Close it; the caller shows the icon and opens the real menu there.
                if !movePanels {
                    await Task.detached(operation: {
                        if let menu = MenuMirror.menu(of: item.element) { MenuMirror.cancel(menu) }
                    }).value
                    return .realMenu
                }
                return .opened
            }
            let panels = WindowWatch.newPanels(of: pids, since: before)
            if !panels.isEmpty {
                if !movePanels { return .panel(Set(panels.map(\.id))) }
                if let anchor = anchorRect?() {
                    for p in panels { MenuMirror.move(p, under: anchor) }
                    // Some popovers place themselves once more after appearing.
                    try? await Task.sleep(for: .milliseconds(150))
                    for p in WindowWatch.newPanels(of: pids, since: before) { MenuMirror.move(p, under: anchor) }
                }
                return .opened
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
        let opened = !WindowWatch.newWindows(of: pids, since: before).isEmpty
            || NSWorkspace.shared.frontmostApplication?.processIdentifier != frontBefore
        return opened ? .opened : .nothing
    }

    /// Closes panels an item opened (pressing the item again, as a toggle) and waits up to 0.6 s for them to go.
    private func closePanels(_ windows: Set<CGWindowID>, of item: AXRef, pids: Set<pid_t>, secondary: Bool) async -> Bool {
        _ = await Task.detached(operation: { MenuBarReader.press(item, secondary: secondary) }).value
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(40))
            let open = Set(WindowWatch.windows(of: pids).map(\.id))
            if open.isDisjoint(with: windows) { return true }
        }
        return false
    }

    /// Hides an item shown for an open that was abandoned before its menu appeared.
    func abandon(_ temporary: Temporary?) {
        if let temporary { endTemporary(temporary.keys, token: temporary.token) }
    }

    func present(_ entries: [MenuEntry], item: AXRef, secondary: Bool, temporary: Temporary?, at origin: NSPoint) async {
        let picker = MirrorPicker()
        let menu = MenuMirror.build(entries, picker: picker)
        if let showMenu {
            // Hung from MenuStack's icon like any menu bar menu: macOS places it right under the icon, fully on screen.
            showMenu(menu)
        } else {
            let visible = NSScreen.screens.first { $0.frame.contains(origin) }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
            let at = MenuCopy.origin(under: CGRect(origin: origin, size: .zero), menuWidth: menu.size.width, visible: visible)
            menu.popUp(positioning: nil, at: at, in: nil)
        }
        if let choice = picker.picked {
            let element = choice.element, path = choice.path
            await Task.detached {
                // An action that shows a dialog keeps the app busy past the timeout: that still counts as done.
                if let element {
                    let result = AXUIElementPerformAction(element.element, kAXPressAction as CFString)
                    if result == .success || result == .cannotComplete { return }
                }
                // The copy came from a menu that has gone since; open it again and press the same entry.
                guard MenuBarReader.press(item, secondary: secondary) else { return }
                for _ in 0..<25 {
                    usleep(40_000)
                    if let real = MenuMirror.menu(of: item.element) {
                        if !MenuMirror.press(path: path, in: real) { MenuMirror.cancel(real) }
                        return
                    }
                }
            }.value
        }
        if let temporary {
            // Let a picked action run while its item is still in the menu bar, then hide it again.
            try? await Task.sleep(for: .milliseconds(400))
            endTemporary(temporary.keys, token: temporary.token)
        }
    }

    private func relatedPIDs(for row: Row) -> Set<pid_t> {
        var pids: Set<pid_t> = [row.pid]
        // A helper's menus can belong to the app it ships inside.
        if let path = row.iconPath {
            for app in NSWorkspace.shared.runningApplications where app.bundleURL?.path == path { pids.insert(app.processIdentifier) }
        }
        return pids
    }

    /// Shows a hidden item for a moment, reads or opens it, and hides it again: after its copied menu closes, or
    /// once whatever it opened has closed.
    private func openByShowing(_ row: Row, secondary: Bool, pids: Set<pid_t>) async -> Prepared {
        guard let list = store.read() else {
            notice = "MenuStack can’t read the menu bar list. Open Settings to allow it again."
            return .nothing
        }
        // Only entries that are off now; they are switched off again afterwards, whoever hid them.
        let keys = entryKeys(for: row.identity, in: list).filter { AppRef(key: $0).flatMap(list.isAllowed(key:)) == false }
        guard !keys.isEmpty else {
            notice = "\(row.appName) didn’t respond. Try clicking its icon in the menu bar."
            return .nothing
        }
        let token = UUID()
        for key in keys { temporaryOwner[key] = token }
        temporarilyShown.formUnion(keys)
        apply(Dictionary(uniqueKeysWithValues: keys.map { ($0, true) }))
        let temporary = Temporary(keys: keys, token: token)

        let snapshot = apps.first { $0.pid == row.pid }
        let index = row.item?.index ?? 0
        // Wait (up to 4 s) for the item to be drawn in a menu bar again. While hidden, macOS parks an item
        // off screen, so an item only counts once it sits on a menu bar.
        var target: MenuBarItem?
        for attempt in 0..<40 {
            try? await Task.sleep(for: .milliseconds(100))
            let fresh: [MenuBarItem] = await Task.detached { snapshot.map { MenuBarReader.items(of: $0) } ?? [] }.value
            let onBar = fresh.filter { $0.frame.map(MenuBarReader.isOnMenuBar) ?? false }
            // Wait for the item that was clicked; any of the app's items will do only on the last try.
            target = onBar.first { $0.index == index } ?? (attempt == 39 || row.item == nil ? onBar.first : nil)
            OpenLog.note("  shown? \(fresh.map { "\($0.frame ?? .zero)" })")
            if target != nil { break }
        }
        guard var target else {
            endTemporary(keys, token: token)
            notice = "\(row.appName) didn’t put its icon back in the menu bar, so MenuStack couldn’t open it."
            return .nothing
        }
        // Let the menu bar finish moving icons, then read where it ended up.
        try? await Task.sleep(for: .milliseconds(200))
        let settled: [MenuBarItem] = await Task.detached { snapshot.map { MenuBarReader.items(of: $0) } ?? [] }.value
        if let again = settled.first(where: { $0.index == target.index }), let f = again.frame, MenuBarReader.isOnMenuBar(f) {
            target = again
        }
        let before = Set(WindowWatch.windows(of: pids).map(\.id))
        let center = target.frame.map { CGPoint(x: $0.midX, y: $0.midY) }
        let shownResult = await read(target.element, pids: pids, secondary: secondary, clickAt: center)
        OpenLog.note("  after showing at \(String(describing: target.frame)): \(shownResult)")
        switch shownResult {
        case .menu(let entries):
            return .menu(entries, item: target.element, secondary: secondary, temporary: temporary)
        case .nothing:
            endTemporary(keys, token: token)
            notice = "\(row.appName) didn’t open its menu. Try again, or open \(row.appName) itself."
            return .nothing
        case .opened, .panel, .realMenu:
            // Hide it again once what it opened closes: seen and gone, or after 10 minutes.
            openTask?.cancel()
            openTask = Task { @MainActor [weak self] in
                // Seen and gone, never seen within 3 s, or after 10 minutes.
                var quiet = 0, elapsed = 0.0, sawMenu = false
                while elapsed < 600 {
                    try? await Task.sleep(for: .milliseconds(300))
                    if Task.isCancelled { break }
                    elapsed += 0.3
                    if WindowWatch.newPanels(of: pids, since: before).isEmpty { quiet += 1 } else { quiet = 0; sawMenu = true }
                    if (sawMenu && quiet >= 2) || (!sawMenu && elapsed >= 3) { break }
                }
                self?.endTemporary(keys, token: token)
            }
            return .opened
        }
    }

    /// Switches entries shown for an open back off, unless a later open of the same app has taken them over.
    /// A key stays in `temporarilyShown` until the write is confirmed; `enforce` retries it.
    private func endTemporary(_ allKeys: [String], token: UUID) {
        let keys = allKeys.filter { temporaryOwner[$0] == token }
        for key in keys { temporaryOwner[key] = nil }
        guard !keys.isEmpty else { return }
        let done = apply(Dictionary(uniqueKeysWithValues: keys.map { ($0, false) }))
        temporarilyShown.subtract(done)
        rebuildRows()
    }

    func clearNotice() { notice = nil }

    var hiddenCount: Int { rows.filter(\.isHidden).count }
}
