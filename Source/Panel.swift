// The drop-down: a non-activating panel under the menu bar icon with a filter field and one row per item.

import AppKit
import SwiftUI

/// State the list view and the panel share.
@MainActor @Observable
final class ListState {
    var query = "" { didSet { if query != oldValue { selection = filtered.isEmpty ? nil : 0 } } }
    var selection: Int?
    var hovered: Int?
    var keyboardMoved = false
    /// Command is held: rows can be dragged to reorder (only while not filtering).
    var commandHeld = false
    var dragID: String?
    var dragOffset: CGFloat = 0
    var canReorder: Bool { query.isEmpty }

    let model: Model
    init(model: Model) { self.model = model }

    var filtered: [Row] {
        let rows = model.rows
        let order = Filter.apply(rows.map(\.listRow), query: query).map(\.id)
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        return order.compactMap { byID[$0] }
    }

    func move(_ delta: Int) {
        selection = Filter.moveSelection(selection, by: delta, count: filtered.count)
        keyboardMoved = true
    }

    var selectedRow: Row? {
        let rows = filtered
        guard let s = selection, rows.indices.contains(s) else { return nil }
        return rows[s]
    }

    var hoveredRow: Row? {
        let rows = filtered
        guard let h = hovered, rows.indices.contains(h) else { return nil }
        return rows[h]
    }

    /// Keeps the selection inside the list when rows come and go while the panel is open.
    func clamp() {
        let count = filtered.count
        if count == 0 { selection = nil } else if let s = selection, s >= count { selection = count - 1 }
        else if selection == nil { selection = 0 }
        if let h = hovered, h >= count { hovered = nil }
    }
}

final class DropPanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?
    var onSecondaryClick: (() -> Void)?
    var onFlags: ((NSEvent.ModifierFlags) -> Void)?
    var anchorTop: CGFloat?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 340, height: 200),
                   styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                   backing: .buffered, defer: true)
        level = .popUpMenu
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var rect = frameRect
        if let top = anchorTop { rect.origin.y = top - rect.height }
        super.setFrame(rect, display: flag)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            // Let an input method finish composing (Return confirms the text, not the row).
            if let editor = firstResponder as? NSTextView, editor.hasMarkedText() { break }
            if onKey?(event) == true { return }
        case .flagsChanged:
            onFlags?(event.modifierFlags)
        case .rightMouseDown:
            onSecondaryClick?(); return
        case .leftMouseDown where event.modifierFlags.contains(.control):
            onSecondaryClick?(); return
        default: break
        }
        super.sendEvent(event)
    }
}

@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    let model: Model
    let state: ListState
    private let panel = DropPanel()
    var openSettings: () -> Void = {}
    /// The newer version on GitHub, if there is one (read while the list draws, so it updates live).
    var availableUpdate: () -> String? = { nil }
    var installUpdate: () -> Void = {}
    /// What the menu bar icon should show: the list open, an app's menu open (with that app's icon), or nothing.
    enum IconState { case closed, list, app(NSImage) }
    var onIconChange: (IconState) -> Void = { _ in }
    private(set) var closedAt = Date.distantPast

    init(model: Model) {
        self.model = model
        self.state = ListState(model: model)
        super.init()
        let view = PanelView(state: state, actions: PanelActions(
            open: { [weak self] row, secondary in self?.activate(row, secondary: secondary) },
            settings: { [weak self] in self?.close(); self?.openSettings() },
            close: { [weak self] in self?.close() },
            update: { [weak self] in self?.availableUpdate() },
            installUpdate: { [weak self] in self?.close(); self?.installUpdate() }
        ))
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        panel.contentViewController = host
        panel.delegate = self
        panel.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        panel.onFlags = { [weak self] flags in self?.state.commandHeld = flags.contains(.command) }
        panel.onSecondaryClick = { [weak self] in
            // Only a right-click or Control-click on a row opens that row's secondary menu.
            guard let self, let row = self.state.hoveredRow else { return }
            self.activate(row, secondary: true)
        }
    }

    var isOpen: Bool { panel.isVisible }

    /// Shows the panel under `anchor` (the status item button's frame on screen), or near the top right of the
    /// screen with the pointer when there is no anchor on that screen.
    func show(below anchor: NSRect?) {
        model.refresh()
        state.query = ""
        state.selection = state.filtered.isEmpty ? nil : 0
        state.commandHeld = NSEvent.modifierFlags.contains(.command)
        state.dragID = nil
        let mouseScreen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let width: CGFloat = 340
        var top: CGFloat, x: CGFloat
        let screen: NSScreen?
        if let anchor, let s = NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) {
            screen = s
            top = anchor.minY - 4
            x = anchor.midX - width / 2
        } else {
            screen = mouseScreen
            let visible = screen?.visibleFrame ?? .zero
            top = visible.maxY - 4
            x = visible.maxX - width - 12
        }
        if let visible = screen?.visibleFrame {
            x = min(max(x, visible.minX + 8), visible.maxX - width - 8)
            top = min(top, visible.maxY)
            panel.maxSize = NSSize(width: width, height: max(240, (visible.height - 40) * 0.7))
        }
        panel.anchorTop = top
        panel.setFrame(NSRect(x: x, y: top - panel.frame.height, width: width, height: panel.frame.height), display: false)
        panel.alphaValue = 1
        panel.makeKeyAndOrderFront(nil)
        onIconChange(.list)
    }

    func close() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        state.dragID = nil
        state.dragOffset = 0
        generation += 1
        closedAt = Date()
        onIconChange(.closed)
        model.clearNotice()
    }

    /// True while a row's menu is being read; the app's own menu may take focus for a moment then.
    private var preparing = false
    private var resignedWhilePreparing = false
    /// Bumped whenever the panel closes, so a slow open the user walked away from is dropped.
    private var generation = 0

    func windowDidResignKey(_ notification: Notification) {
        if preparing { resignedWhilePreparing = true; return }
        close()
    }

    /// Opens a row: its app's menu replaces the list at the same spot, as a normal Mac menu.
    private func activate(_ row: Row, secondary: Bool) {
        guard !preparing else { return }
        preparing = true
        resignedWhilePreparing = false
        let started = generation
        // The icon becomes the clicked app's icon right away, while its menu loads.
        onIconChange(.app(StatusIcon.appIcon(path: row.iconPath, pid: row.pid)))
        Task { @MainActor [weak self] in
            guard let self else { return }
            let prepared = await self.model.prepareOpen(row, secondary: secondary)
            self.preparing = false
            let abandoned = self.generation != started || !self.panel.isVisible
            switch prepared {
            case let .menu(entries, item, secondary, temporary):
                guard !abandoned else {
                    self.model.abandon(temporary)
                    self.onIconChange(self.panel.isVisible ? .list : .closed)
                    return
                }
                let origin = NSPoint(x: self.panel.frame.minX, y: self.panel.frame.maxY)
                self.close()
                self.onIconChange(.app(StatusIcon.appIcon(path: row.iconPath, pid: row.pid)))
                await self.model.present(entries, item: item, secondary: secondary, temporary: temporary, at: origin)
                self.closedAt = Date()
                self.onIconChange(.closed)
            case .opened:
                self.close()
            case .nothing:
                // Keep the list open with the notice, unless the user moved on to something else.
                if abandoned { self.onIconChange(self.panel.isVisible ? .list : .closed); return }
                self.onIconChange(.list)
                if self.resignedWhilePreparing && NSApp.keyWindow !== self.panel { self.close() }
                else { self.panel.makeKey() }
            }
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        switch Int(event.keyCode) {
        case 125 where event.modifierFlags.contains([.command, .option]),
             126 where event.modifierFlags.contains([.command, .option]):
            // Command-Option-Up/Down moves the selected row (the keyboard way to reorder).
            guard state.canReorder, let row = state.selectedRow,
                  let index = model.rows.firstIndex(where: { $0.id == row.id }) else { return true }
            withAnimation(.snappy(duration: 0.2)) {
                model.moveRow(row.id, to: index + (event.keyCode == 125 ? 1 : -1))
            }
            state.selection = state.filtered.firstIndex { $0.id == row.id }
            state.keyboardMoved = true
            return true
        case 125: state.move(1); return true                       // down
        case 126: state.move(-1); return true                      // up
        case 36, 76:                                               // return, enter
            if let row = state.selectedRow { activate(row, secondary: event.modifierFlags.contains(.control)) }
            return true
        case 53:                                                   // escape
            if state.query.isEmpty { close() } else { state.query = "" }
            return true
        default:
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "," {
                close(); openSettings(); return true
            }
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "w" {
                close(); return true
            }
            return false
        }
    }
}

/// MenuStack's own accent: the yellow of its icon. Used for its own marks (setup steps, the update button);
/// the list's selection keeps the system highlight so it matches the native app menus that replace it.
enum Brand {
    static let accent = Color(red: 1.0, green: 0.839, blue: 0.039)
    static let ink = Color(red: 0.067, green: 0.067, blue: 0.067)
}

struct PanelActions {
    let open: (Row, Bool) -> Void
    let settings: () -> Void
    let close: () -> Void
    let update: () -> String?
    let installUpdate: () -> Void
}

// MARK: - Views

struct PanelView: View {
    @Bindable var state: ListState
    let actions: PanelActions
    @FocusState private var fieldFocused: Bool

    private var model: Model { state.model }

    var body: some View {
        VStack(spacing: 0) {
            searchField
            Divider().opacity(0.5)
            content
            Divider().opacity(0.5)
            footer
        }
        .frame(width: 340)
        .background(VisualEffect().ignoresSafeArea())
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
        .onAppear { fieldFocused = true }
        .onChange(of: model.rows) { _, _ in state.clamp() }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 13, weight: .medium))
            TextField("", text: $state.query, prompt: Text("Type to filter"))
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($fieldFocused)
            if !state.query.isEmpty {
                Button { state.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear filter")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    @ViewBuilder
    private var content: some View {
        if !model.axTrusted {
            Message(symbol: "hand.raised", title: "MenuStack needs Accessibility",
                    text: "It reads and opens menu bar items through Accessibility.",
                    button: "Open Settings", action: actions.settings)
        } else {
            let rows = state.filtered
            VStack(spacing: 0) {
                if !model.listAccess {
                    Banner(text: "Hiding is off until you allow the menu bar list.", button: "Set Up", action: actions.settings)
                }
                if let notice = model.notice {
                    Banner(text: notice, button: nil, action: {})
                }
                if rows.isEmpty {
                    if state.query.isEmpty {
                        Message(symbol: "checkmark.circle", title: model.listAccess ? "Nothing hidden yet" : "No menu bar items found",
                                text: model.listAccess ? "Choose which apps to hide in Settings." : "Open an app with a menu bar icon.",
                                button: "Choose Apps…", action: actions.settings)
                    } else {
                        Text("No items match “\(state.query)”")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 22)
                    }
                } else {
                    list(rows)
                }
            }
        }
    }

    private func list(_ rows: [Row]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if model.showVisibleItems, index == 0 || rows[index - 1].isHidden != row.isHidden {
                            SectionLabel(text: row.isHidden ? "Hidden" : "In the menu bar")
                        }
                        RowView(row: row, selected: state.selection == index,
                                 grabbable: state.commandHeld && state.canReorder,
                                 dragging: state.dragID == row.id)
                            .id(row.id)
                            .contentShape(Rectangle())
                            .offset(y: state.dragID == row.id ? state.dragOffset : 0)
                            .zIndex(state.dragID == row.id ? 1 : 0)
                            .gesture(reorderDrag(row: row, index: index))
                            .onHover { inside in
                                if inside { state.selection = index; state.hovered = index; state.keyboardMoved = false }
                                else if state.hovered == index { state.hovered = nil }
                            }
                            .onTapGesture { actions.open(row, false) }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { actions.open(row, false) }
                            .accessibilityAction(named: "Show Secondary Menu") { actions.open(row, true) }
                    }
                }
                .padding(6)
            }
            .scrollIndicators(.automatic)
            .frame(height: listHeight(rows))
            .onChange(of: state.selection) { _, new in
                guard state.keyboardMoved, let new, rows.indices.contains(new) else { return }
                proxy.scrollTo(rows[new].id)
            }
        }
    }

    /// Command-drag a row to move it within its section, like Command-dragging icons in the menu bar.
    private func reorderDrag(row: Row, index: Int) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                if state.dragID == nil {
                    // Only a drag that starts with Command held reorders, so pressing it mid-drag can't make a row jump.
                    guard state.canReorder, NSEvent.modifierFlags.contains(.command),
                          abs(value.translation.height) < 12 else { return }
                    state.dragID = row.id
                }
                guard state.dragID == row.id else { return }
                state.dragOffset = value.translation.height
            }
            .onEnded { value in
                guard state.dragID == row.id else { return }
                let steps = Int((value.translation.height / 41).rounded())
                withAnimation(.snappy(duration: 0.22)) {
                    if steps != 0, let at = model.rows.firstIndex(where: { $0.id == row.id }) {
                        model.moveRow(row.id, to: at + steps)
                    }
                    state.dragID = nil
                    state.dragOffset = 0
                }
                state.selection = state.filtered.firstIndex { $0.id == row.id }
            }
    }

    private func listHeight(_ rows: [Row]) -> CGFloat {
        let sections = model.showVisibleItems ? Set(rows.map(\.isHidden)).count : 0
        let natural = CGFloat(rows.count) * 41 + CGFloat(sections) * 26 + 12
        return min(natural, 41 * 12 + 12)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(summary).font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            if let version = actions.update() {
                // The update cue: one click downloads, checks and installs it.
                Button(action: actions.installUpdate) {
                    Label("Update to \(version)", systemImage: "arrow.down.circle.fill")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Brand.ink)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Brand.accent))
                }
                .buttonStyle(.plain)
                    .help("Download and install MenuStack \(version)")
            } else {
                Text("↩ open   ⌃↩ menu").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            Button(action: actions.settings) { Image(systemName: "gearshape").font(.system(size: 13)) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Settings (⌘,)").accessibilityLabel("Settings")
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
    }

    private var summary: String {
        let n = model.hiddenCount
        return n == 1 ? "1 hidden" : "\(n) hidden"
    }
}

struct RowView: View {
    let row: Row
    let selected: Bool
    var grabbable = false
    var dragging = false

    var body: some View {
        HStack(spacing: 10) {
            AppIcon(path: row.iconPath, pid: row.pid).frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.appName).font(.system(size: 13, weight: .medium)).lineLimit(1)
                if let detail = row.detail {
                    Text(detail).font(.system(size: 11)).lineLimit(1)
                        .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                }
            }
            Spacer(minLength: 4)
            if grabbable {
                Image(systemName: "line.3.horizontal").font(.system(size: 12, weight: .semibold)).opacity(0.6)
                    .accessibilityHidden(true)
            } else if selected {
                Image(systemName: "return").font(.system(size: 11, weight: .semibold)).opacity(0.8)
            }
        }
        .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .padding(.horizontal, 8)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? Color.accentColor : .clear))
        .shadow(color: .black.opacity(dragging ? 0.25 : 0), radius: 8, y: 3)
        .scaleEffect(dragging ? 1.02 : 1)
    }
}

struct AppIcon: View {
    let path: String?
    let pid: pid_t

    var body: some View {
        Image(nsImage: IconCache.icon(path: path, pid: pid)).resizable().interpolation(.high)
    }
}

@MainActor
enum IconCache {
    static var cache: [String: NSImage] = [:]

    static func icon(path: String?, pid: pid_t) -> NSImage {
        let key = path ?? "pid:\(pid)"
        if let image = cache[key] { return image }
        let image: NSImage
        if let path { image = NSWorkspace.shared.icon(forFile: path) }
        else if let app = NSRunningApplication(processIdentifier: pid), let icon = app.icon { image = icon }
        else { image = NSWorkspace.shared.icon(for: .applicationBundle) }
        image.size = NSSize(width: 32, height: 32)
        cache[key] = image
        return image
    }
}

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold)).tracking(0.6)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 4)
    }
}

struct Banner: View {
    let text: String
    let button: String?
    let action: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
            Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let button { Button(button, action: action).controlSize(.small) }
        }
        .padding(10)
        .background(.orange.opacity(0.1))
    }
}

struct Message: View {
    let symbol: String
    let title: String
    let text: String
    let button: String
    let action: () -> Void
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 26, weight: .light)).foregroundStyle(.secondary)
            Text(title).font(.system(size: 14, weight: .semibold))
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button(button, action: action).controlSize(.regular).padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22).padding(.horizontal, 20)
    }
}

#if SNAPSHOT
/// Offscreen renders can't blur what is behind a window, so snapshots use a flat menu-like fill.
struct VisualEffect: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View { scheme == .dark ? Color(white: 0.17) : Color(white: 0.975) }
}
#else
struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .menu
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
#endif
