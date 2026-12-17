// Access to macOS's own "Allow in the Menu Bar" list (System Settings > Menu Bar).
//
// The list is one key in Control Center's group container. That folder is protected; the user grants MenuStack
// this one file by picking it in an Open panel. Reads and writes go through CFPreferences with the file's
// absolute path, so cfprefsd and Control Center see each change at once.

import AppKit

@MainActor
final class AllowListStore {
    static let folder = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Group Containers/group.com.apple.controlcenter/Library/Preferences", isDirectory: true)
    static let file = folder.appendingPathComponent("group.com.apple.controlcenter.plist")
    static let key = "trackedApplications"
    private static let bookmarkKey = "allowListBookmark"

    private var scopedURL: URL?

    init() {
        restoreBookmark()
    }

    /// True if this process can open the file (the user granted it, or MenuStack has Full Disk Access).
    var hasAccess: Bool {
        let fd = open(Self.file.path, O_RDONLY)
        if fd >= 0 { close(fd); return true }
        return false
    }

    /// The current list, read fresh (CFPreferences caches what it read and the system adds entries).
    func read() -> AllowList? {
        let appID = Self.file.path as CFString
        CFPreferencesAppSynchronize(appID)
        guard let data = CFPreferencesCopyAppValue(Self.key as CFString, appID) as? Data else { return nil }
        return try? AllowList(data: data)
    }

    @discardableResult
    func write(_ list: AllowList) -> Bool {
        guard let data = try? list.encoded() else { return false }
        let appID = Self.file.path as CFString
        CFPreferencesSetAppValue(Self.key as CFString, data as CFData, appID)
        return CFPreferencesAppSynchronize(appID)
    }

    /// Shows an Open panel on the file's folder with only that file selectable. Returns true once access works.
    func requestAccess() -> Bool {
        let panel = NSOpenPanel()
        panel.title = "Allow MenuStack to Use the Menu Bar List"
        panel.message = "Select “group.com.apple.controlcenter.plist” and click Allow. MenuStack only switches apps on and off in this list, the same switches as System Settings › Menu Bar."
        panel.prompt = "Allow"
        panel.directoryURL = Self.folder
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = false
        panel.treatsFilePackagesAsDirectories = false
        let delegate = OnlyThisFile()
        panel.delegate = delegate
        NSApp.activate()
        let response = panel.runModal()
        withExtendedLifetime(delegate) {}
        guard response == .OK, let url = panel.url,
              url.standardizedFileURL.path == Self.file.standardizedFileURL.path else { return hasAccess }
        saveBookmark(for: url)
        return hasAccess
    }

    private func saveBookmark(for url: URL) {
        if let data = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        }
    }

    private func restoreBookmark() {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale),
              url.standardizedFileURL.path == Self.file.standardizedFileURL.path else {
            UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
            return
        }
        if url.startAccessingSecurityScopedResource() { scopedURL = url }
        if stale { saveBookmark(for: url) }
    }

    /// Opens System Settings at the Menu Bar pane, where the same switches live.
    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Lets the Open panel enable only the allow-list file.
private final class OnlyThisFile: NSObject, NSOpenSavePanelDelegate {
    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        url.hasDirectoryPath || url.lastPathComponent == AllowListStore.file.lastPathComponent
    }
}
