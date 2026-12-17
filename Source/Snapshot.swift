// Snapshot builds only (./build.sh snapshot): renders the real views with demo data to PNGs, offscreen,
// for the README screenshots and the release video. Never part of a release build.

#if SNAPSHOT
import AppKit
import SwiftUI

@MainActor
enum Snapshot {
    struct DemoApp {
        let name: String
        let detail: String?
        let symbol: String
        let colors: (UInt32, UInt32)
        let hidden: Bool
    }

    static let apps: [DemoApp] = [
        DemoApp(name: "Clipnest", detail: "38 clips", symbol: "doc.on.clipboard.fill", colors: (0xFF7A45, 0xFF4D2E), hidden: true),
        DemoApp(name: "Weatherline", detail: "Denver · 41° Clear", symbol: "cloud.sun.fill", colors: (0x4FA8FF, 0x2D6CF6), hidden: true),
        DemoApp(name: "Focus Timer", detail: "18:42 left", symbol: "timer", colors: (0xFF5A7A, 0xE8325A), hidden: true),
        DemoApp(name: "Tunnelbox", detail: "Connected · Chicago", symbol: "lock.shield.fill", colors: (0x3DDC97, 0x14A86B), hidden: true),
        DemoApp(name: "Daybar", detail: "Standup in 12 min", symbol: "calendar", colors: (0xFFB020, 0xF08A00), hidden: true),
        DemoApp(name: "Brightbar", detail: "Display 70%", symbol: "sun.max.fill", colors: (0xFFD54A, 0xF5B800), hidden: true),
        DemoApp(name: "Netpulse", detail: "↓ 2.4 MB/s  ↑ 180 KB/s", symbol: "waveform.path.ecg", colors: (0x8C7BFF, 0x5B45F0), hidden: true),
        DemoApp(name: "Keycast", detail: "Showing keystrokes", symbol: "keyboard.fill", colors: (0x5C6B7A, 0x37424D), hidden: true),
        DemoApp(name: "Shelfy", detail: "3 files on the shelf", symbol: "tray.full.fill", colors: (0x35C4E8, 0x1494C4), hidden: true),
        DemoApp(name: "Wordswap", detail: "English → Spanish", symbol: "character.bubble.fill", colors: (0xC46BFF, 0x9B3BF0), hidden: true),
        DemoApp(name: "Tunebar", detail: "Lo-fi Morning Mix", symbol: "music.note", colors: (0xFF5FA2, 0xE0307D), hidden: true),
        DemoApp(name: "Awake", detail: "Keeping the Mac awake", symbol: "cup.and.saucer.fill", colors: (0xB07A4F, 0x7F5330), hidden: true),
        DemoApp(name: "Snapframe", detail: nil, symbol: "camera.viewfinder", colors: (0x2E3440, 0x11151C), hidden: false),
        DemoApp(name: "Uptimer", detail: "Up 4 days", symbol: "clock.arrow.circlepath", colors: (0x66D17A, 0x2FA84A), hidden: false),
    ]

    static func icon(for app: DemoApp, size: CGFloat = 64) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let tile = rect.insetBy(dx: size * 0.06, dy: size * 0.06)
            let path = NSBezierPath(roundedRect: tile, xRadius: size * 0.22, yRadius: size * 0.22)
            NSGradient(colors: [color(app.colors.0), color(app.colors.1)])!.draw(in: path, angle: -90)
            let config = NSImage.SymbolConfiguration(pointSize: size * 0.42, weight: .semibold)
                .applying(.init(paletteColors: [.white]))
            if let glyph = NSImage(systemSymbolName: app.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let g = glyph.size
                glyph.draw(in: NSRect(x: rect.midX - g.width / 2, y: rect.midY - g.height / 2, width: g.width, height: g.height))
            }
            return true
        }
    }

    static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    static func rows() -> [Row] {
        apps.enumerated().map { i, app in
            IconCache.cache["demo:\(app.name)"] = icon(for: app)
            return Row(id: "\(i)", appName: app.name, detail: app.detail, iconPath: "demo:\(app.name)", pid: pid_t(1000 + i),
                       identity: AppIdentity(bundleID: "demo.\(i)", executablePath: nil), isHidden: app.hidden, item: nil)
        }
    }

    static func choices() -> [HideChoice] {
        apps.map { app in
            HideChoice(id: app.name, name: app.name, iconPath: "demo:\(app.name)", keys: [app.name], isHidden: app.hidden, isRunning: true)
        }.sorted { $0.name < $1.name }
    }

    static func run() {
        NSApp.setActivationPolicy(.prohibited)
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MENUSTACK_SNAPSHOT_DIR"] ?? "docs/snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        if let icon = NSImage(contentsOfFile: "Source/icon.png") { NSApp.applicationIconImage = icon }

        let all = rows()
        let hiddenOnly = all.filter(\.isHidden).sorted { $0.appName < $1.appName }

        // Demo icons, for the menu bar drawn in the video.
        let iconDir = out.appendingPathComponent("icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: iconDir, withIntermediateDirectories: true)
        for app in apps { write(icon(for: app, size: 128), to: iconDir.appendingPathComponent("\(app.name).png")) }
        write(StatusIcon.image(), scale: 4, to: iconDir.appendingPathComponent("status-icon.png"))

        func panel(_ name: String, query: String = "", selection: Int? = 0, showVisible: Bool = false,
                   rows: [Row]? = nil, dark: Bool = false, update: String? = nil) {
            let model = Model(demoRows: rows ?? (showVisible ? all : hiddenOnly), demoChoices: choices(), showVisible: showVisible)
            let state = ListState(model: model)
            state.query = query
            state.selection = selection
            let view = PanelView(state: state, actions: PanelActions(open: { _, _ in }, settings: {}, close: {}, update: { update }, installUpdate: {}))
            render(view, width: 340, dark: dark, to: out.appendingPathComponent("\(name).png"))
        }

        for i in 0..<5 { panel("panel-sel\(i)", selection: i) }
        let typed = ["", "w", "wo", "wor", "word"]
        for (i, q) in typed.enumerated() where i > 0 { panel("panel-type\(i)", query: q) }
        panel("panel-type-we", query: "we")
        panel("panel-dark", selection: 1, dark: true)
        let mixed = Array(hiddenOnly.prefix(6)) + all.filter { !$0.isHidden }
        panel("panel-visible", selection: 0, showVisible: true, rows: mixed)
        panel("panel-empty", selection: nil, rows: [])
        panel("panel-update", selection: 1, update: "1.0.2")
        panel("panel-update-dark", selection: 1, dark: true, update: "1.0.2")

        let prefs = Preferences()
        let settingsModel = Model(demoRows: hiddenOnly, demoChoices: choices())
        for dark in [false, true] {
            let view = SettingsView(model: settingsModel, prefs: prefs, updater: Updater(), quit: {})
                .frame(height: 1180)
            render(view, width: 500, dark: dark, to: out.appendingPathComponent(dark ? "settings-dark.png" : "settings.png"))
        }
        // First run: nothing allowed yet, so Settings shows the two setup steps.
        let fresh = Model(demoRows: [], demoChoices: [], setUp: false)
        render(SettingsView(model: fresh, prefs: prefs, updater: Updater(), quit: {}).frame(height: 900),
               width: 500, dark: false, to: out.appendingPathComponent("settings-first-run.png"))
        print("snapshots in \(out.path)")
    }

    static func render<V: View>(_ view: V, width: CGFloat, dark: Bool, to url: URL) {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light).environment(\.controlActiveState, .key))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: max(size.height, 1))
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        host.layoutSubtreeIfNeeded()
        let bounds = host.bounds
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2), pixelsHigh: Int(bounds.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = bounds.size
        host.cacheDisplay(in: bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    static func write(_ image: NSImage, scale: CGFloat = 1, to url: URL) {
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif
