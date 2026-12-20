// The Settings window, which doubles as first-run setup.

import AppKit
import ServiceManagement
import SwiftUI

@MainActor @Observable
final class Preferences {
    var shortcutID: String {
        didSet { UserDefaults.standard.set(shortcutID, forKey: "shortcut"); onShortcutChange(shortcutID) }
    }
    var shortcutTaken = false
    var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled
    var loginNeedsApproval: Bool = SMAppService.mainApp.status == .requiresApproval
    var loginError: String?
    @ObservationIgnored var onShortcutChange: (String) -> Void = { _ in }

    init() {
        shortcutID = UserDefaults.standard.string(forKey: "shortcut") ?? ShortcutPreset.defaultID
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "macOS didn’t accept the change. You can add MenuStack in System Settings › General › Login Items."
        }
        readLoginStatus()
    }

    func readLoginStatus() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled || status == .requiresApproval
        loginNeedsApproval = status == .requiresApproval
    }
}

struct SettingsView: View {
    let model: Model
    @Bindable var prefs: Preferences
    @Bindable var updater: Updater
    let quit: () -> Void

    var body: some View {
        Form {
            header
            if !model.axTrusted || !model.listAccess || (model.listAccess && !model.listReadable) { setup }
            hideSection
            general
            updates
            Section {
                HStack {
                    Button("Restore All Icons") { model.restoreAll(forget: true) }
                        .help("Turn every app MenuStack hid back on and clear the list")
                    Button("Reset List Order") { model.resetOrder() }
                        .disabled(!model.hasCustomOrder)
                        .help("Hold Command and drag rows in the list to arrange them; this puts them back in name order.")
                    Spacer()
                    Button("Quit MenuStack", action: quit)
                }
            } footer: {
                Text("Quitting also puts every hidden icon back. MenuStack hides them again next time it starts.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .frame(minHeight: 520, idealHeight: 680)
        .onAppear { model.refresh(); prefs.readLoginStatus() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text("MenuStack").font(.system(size: 20, weight: .bold))
                Text("Stop losing icons behind the notch. Click the MenuStack icon or press \(ShortcutPreset.preset(id: prefs.shortcutID)?.label ?? "its shortcut") to see your hidden icons.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    private var setup: some View {
        Section {
            StepRow(done: model.axTrusted, number: 1, title: "Allow Accessibility",
                    text: "Lets MenuStack read your menu bar items and open their menus, the same way VoiceOver does. You allow it once; updates keep it.",
                    button: "Open Accessibility Settings", action: model.requestAccessibility)
            StepRow(done: model.listAccess && model.listReadable, number: 2, title: "Allow the menu bar list",
                    text: model.listAccess && !model.listReadable
                        ? "MenuStack can open the file but couldn’t read the list in it. Open System Settings › Menu Bar once, then try again."
                        : "Lets MenuStack hide icons. Pick the file it shows you: it holds the Allow in the Menu Bar switches from System Settings, and MenuStack only flips those.",
                    button: "Choose File…", action: model.requestListAccess)
        } header: {
            Text("Set up")
        }
    }

    private var hideSection: some View {
        Section {
            if model.choices.isEmpty {
                Text(model.listAccess ? "Apps with menu bar icons appear here. Open one, or click Refresh." : "Finish setup to choose apps to hide.")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.choices) { choice in
                Toggle(isOn: Binding(get: { choice.isHidden }, set: { model.setHidden(choice, $0) })) {
                    HStack(spacing: 8) {
                        Image(nsImage: IconCache.icon(path: choice.iconPath, pid: 0)).resizable().frame(width: 20, height: 20)
                        Text(choice.name)
                        if !choice.isRunning { Text("not running").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .toggleStyle(.switch)
                .disabled(!model.listReadable)
            }
        } header: {
            HStack {
                Text("Hide these apps’ icons")
                Spacer()
                Button("Refresh") { model.refresh() }.controlSize(.small).disabled(!model.axTrusted)
            }
        } footer: {
            Text("Hidden icons leave the menu bar and live in MenuStack’s list. The clock, Control Center, Focus and the camera and microphone indicators are never touched.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var general: some View {
        Section("General") {
            Picker("Keyboard shortcut", selection: $prefs.shortcutID) {
                ForEach(ShortcutPreset.all, id: \.id) { Text($0.label).tag($0.id) }
                Text("None").tag(ShortcutPreset.offID)
            }
            if prefs.shortcutTaken {
                Text("Another app already uses this shortcut. Pick a different one.").font(.footnote).foregroundStyle(.orange)
            }
            Toggle("Open at login", isOn: Binding(get: { prefs.launchAtLogin }, set: { prefs.setLaunchAtLogin($0) }))
            if let error = prefs.loginError { Text(error).font(.footnote).foregroundStyle(.orange) }
            if prefs.loginNeedsApproval {
                HStack {
                    Text("macOS needs you to allow MenuStack in Login Items.").font(.footnote).foregroundStyle(.orange)
                    Spacer()
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }.controlSize(.small)
                }
            }
            Toggle("Also list icons still in the menu bar", isOn: Binding(get: { model.showVisibleItems }, set: { model.showVisibleItems = $0 }))
        }
    }

    private var updates: some View {
        Section {
            Toggle("Check for updates automatically (once a day)", isOn: $updater.automatic)
            HStack {
                Text("Version \(updater.current.description)").foregroundStyle(.secondary)
                Spacer()
                if let v = updater.updateAvailable {
                    Button("Release Notes") { updater.openReleasePage() }
                    Button("Update to \(v.description)") { updater.update() }.buttonStyle(.borderedProminent)
                } else {
                    Button("Check for Updates") { updater.check() }
                        .disabled(updater.state == .checking || updater.state == .downloading)
                }
            }
            if let status = updateStatus { Text(status).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("Updates")
        } footer: {
            Text("A check is one request to GitHub for the latest MenuStack release. Nothing else is sent, and MenuStack makes no other network requests.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var updateStatus: String? {
        switch updater.state {
        case .idle:
            guard let last = updater.lastCheck else { return nil }
            let when = last.formatted(.relative(presentation: .named))
            // Only a result this version found is shown; otherwise a check is on its way (see Updater.checkIfDue).
            guard updater.lastCheckedBy == updater.current.description else { return "Last checked \(when)." }
            return ReleaseCheck.lastResultText(found: updater.lastFound, current: updater.current.description, when: when)
        case .checking: return "Checking…"
        case .upToDate: return "MenuStack is up to date."
        case .available(let v): return "MenuStack \(v.description) is available. Updating restarts MenuStack."
        case .downloading: return "Downloading and checking the update…"
        case .failed(let message): return message
        }
    }
}

struct StepRow: View {
    let done: Bool
    let number: Int
    let title: String
    let text: String
    let button: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? Color.green : Brand.accent).frame(width: 22, height: 22)
                if done { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white) }
                else { Text("\(number)").font(.system(size: 12, weight: .bold)).foregroundStyle(Brand.ink) }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !done { Button(button, action: action).padding(.top, 2) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title), \(done ? "done" : "to do")")
    }
}
