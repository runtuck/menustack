// Pure logic with no AppKit: the allow-list format, item matching, filtering, versions and release checks.
// Everything here is covered by Tests/main.swift.

import ApplicationServices
import CryptoKit
import Foundation

/// AXUIElement is a CF type that is safe to use from any thread; this wrapper lets it cross actors.
struct AXRef: @unchecked Sendable {
    let element: AXUIElement
}

// MARK: - Allow list (System Settings > Menu Bar > Allow in the Menu Bar)

/// How the allow list names an app: by bundle ID, or by the path of an ad-hoc signed binary.
enum AppRef: Hashable, Sendable, CustomStringConvertible {
    case bundle(String)
    case binary(String) // absolute file path, no "file://"

    /// Reads `{bundle: {_0: "id"}}` or `{adhocBinary: {_0: {relative: "file:///…"}}}`.
    init?(plist: Any) {
        guard let dict = plist as? [String: Any] else { return nil }
        if let inner = dict["bundle"] as? [String: Any], let id = inner["_0"] as? String, !id.isEmpty {
            self = .bundle(id)
        } else if let inner = dict["adhocBinary"] as? [String: Any],
                  let loc = inner["_0"] as? [String: Any],
                  let rel = loc["relative"] as? String,
                  let path = AppRef.path(fromFileURL: rel) {
            self = .binary(path)
        } else {
            return nil
        }
    }

    static func path(fromFileURL string: String) -> String? {
        guard let url = URL(string: string), url.isFileURL else { return nil }
        let path = url.standardizedFileURL.path
        return path.isEmpty ? nil : path
    }

    /// A stable string key, used to remember hidden apps between launches.
    var key: String {
        switch self {
        case .bundle(let id): return "bundle:" + id
        case .binary(let path): return "binary:" + path
        }
    }

    init?(key: String) {
        if key.hasPrefix("bundle:") {
            let id = String(key.dropFirst(7)); guard !id.isEmpty else { return nil }
            self = .bundle(id)
        } else if key.hasPrefix("binary:") {
            let path = String(key.dropFirst(7)); guard path.hasPrefix("/") else { return nil }
            self = .binary(path)
        } else { return nil }
    }

    var description: String { key }
}

/// What we know about a running process that owns a menu bar item.
struct AppIdentity: Hashable, Sendable {
    var bundleID: String?
    var executablePath: String?

    func matches(_ ref: AppRef) -> Bool {
        switch ref {
        case .bundle(let id): return bundleID == id
        case .binary(let path): return executablePath.map { standardize($0) == standardize(path) } ?? false
        }
    }

    private func standardize(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.path }
}

struct AllowEntry: Equatable, Sendable {
    let index: Int            // index of the entry dictionary in the raw array
    let key: AppRef
    let locations: [AppRef]   // menuItemLocations
    let isAllowed: Bool
}

enum AllowListError: Error, Equatable {
    case notAPropertyList
    case unexpectedShape
}

/// The decoded `trackedApplications` value. Only `isAllowed` is ever changed; every other field is written back
/// exactly as read, because the system ignores entries it did not make itself.
struct AllowList {
    private(set) var raw: [Any]
    private(set) var entries: [AllowEntry]

    init(data: Data) throws {
        let obj: Any
        do { obj = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) }
        catch { throw AllowListError.notAPropertyList }
        guard let array = obj as? [Any], array.count % 2 == 0 else { throw AllowListError.unexpectedShape }
        raw = array
        entries = []
        var i = 0
        while i + 1 < array.count {
            if let key = AppRef(plist: array[i]), let entry = array[i + 1] as? [String: Any] {
                let locs = (entry["menuItemLocations"] as? [Any] ?? []).compactMap { AppRef(plist: $0) }
                let allowed = (entry["isAllowed"] as? Bool) ?? true
                entries.append(AllowEntry(index: i + 1, key: key, locations: locs, isAllowed: allowed))
            }
            // Pairs we do not understand are kept as they are and never touched.
            i += 2
        }
    }

    /// The entries that switch an app's items. An app with an entry of its own is switched by that entry alone;
    /// a helper with none is switched by the entries that list it among their item locations.
    func entryIndices(for app: AppIdentity) -> [Int] {
        let own = entries.filter { app.matches($0.key) }
        if !own.isEmpty { return own.map(\.index) }
        return entries.filter { $0.locations.contains(where: app.matches) }.map(\.index)
    }

    func entry(at index: Int) -> AllowEntry? { entries.first { $0.index == index } }

    func entryIndex(forKey ref: AppRef) -> Int? { entries.first { $0.key == ref }?.index }

    /// True if any entry that switches this app is allowed (its items are in the menu bar).
    func isAllowed(_ app: AppIdentity) -> Bool? {
        let idx = entryIndices(for: app)
        guard !idx.isEmpty else { return nil }
        return idx.contains { entry(at: $0)?.isAllowed ?? true }
    }

    /// Sets `isAllowed` on the given entries. Returns true if anything changed. A missing `isAllowed` means
    /// allowed and is left missing when allowing; an integer value stays an integer.
    @discardableResult
    mutating func setAllowed(_ allowed: Bool, at indices: [Int]) -> Bool {
        var changed = false
        for index in Set(indices) {
            guard index > 0, index < raw.count, var dict = raw[index] as? [String: Any] else { continue }
            let current = dict["isAllowed"]
            let currentValue = (current as? Bool) ?? true
            if currentValue == allowed { continue }
            if let number = current as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
                dict["isAllowed"] = allowed ? 1 : 0
            } else {
                dict["isAllowed"] = allowed
            }
            raw[index] = dict
            if let pos = entries.firstIndex(where: { $0.index == index }) {
                let e = entries[pos]
                entries[pos] = AllowEntry(index: e.index, key: e.key, locations: e.locations, isAllowed: allowed)
            }
            changed = true
        }
        return changed
    }

    /// Every entry keyed by `ref` (normally one).
    /// MenuStack's own entries (matched by its key only, never by another app's locations): their keys, and
    /// which are switched off. MenuStack is where hidden icons live, so it never hides itself.
    func ownEntries(_ me: AppIdentity) -> (keys: Set<String>, switchedOff: Set<String>) {
        let own = entries.filter { me.matches($0.key) }
        return (Set(own.map(\.key.key)), Set(own.filter { !$0.isAllowed }.map(\.key.key)))
    }

    func entryIndices(forKey ref: AppRef) -> [Int] { entries.filter { $0.key == ref }.map(\.index) }

    /// nil if no entry has this key; otherwise whether every one of them is allowed.
    func isAllowed(key ref: AppRef) -> Bool? {
        let matching = entries.filter { $0.key == ref }
        return matching.isEmpty ? nil : matching.allSatisfy(\.isAllowed)
    }

    func encoded() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: raw, format: .binary, options: 0)
    }
}

// MARK: - Display names

enum AppNaming {
    /// For a helper inside another app (`Outer.app/Contents/Library/LoginItems/Helper.app`), the outer app's
    /// bundle path; otherwise nil.
    static func outerAppPath(ofBundlePath path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard let firstApp = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        // Only when another .app sits deeper inside the first one.
        guard parts[(firstApp + 1)...].contains(where: { $0.hasSuffix(".app") }) else { return nil }
        return "/" + parts[...firstApp].joined(separator: "/")
    }

    /// Strips a trailing ".app" and common helper suffixes for a friendlier fallback name.
    static func cleanName(_ name: String) -> String {
        var n = name
        if n.hasSuffix(".app") { n.removeLast(4) }
        for suffix in [" Menu Bar Extra", "MenuBarExtra", " Helper", "Helper", " Agent", "Agent", "Monitor"]
        where n.count > suffix.count && n.hasSuffix(suffix) {
            n.removeLast(suffix.count)
            break
        }
        return n.trimmingCharacters(in: .whitespaces)
    }

    /// The text shown under the app name: the item's own title, description or help, whichever says something
    /// the app name does not already say.
    static func detail(appName: String, title: String?, description: String?, help: String?) -> String? {
        for candidate in [title, description, help] {
            guard let raw = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { continue }
            let text = raw.count > 80 ? String(raw.prefix(79)) + "…" : raw
            if text.caseInsensitiveCompare(appName) == .orderedSame { continue }
            if ["status item", "menu extra", "item-0", "menubar item"].contains(text.lowercased()) { continue }
            return text
        }
        return nil
    }
}

// MARK: - Filtering

struct ListRow: Equatable, Sendable {
    var id: String
    var appName: String
    var detail: String?
}

enum Filter {
    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Score for one row, or nil if it does not match. Every word of the query must appear in the app name or
    /// detail. Higher is better: app name prefix, then word prefix, then anywhere.
    static func score(_ row: ListRow, query: String) -> Int? {
        let words = fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if words.isEmpty { return 0 }
        let name = fold(row.appName)
        let detail = fold(row.detail ?? "")
        let haystack = name + " " + detail
        var total = 0
        for word in words {
            if name.hasPrefix(word) { total += 100 }
            else if haystack.split(separator: " ").contains(where: { $0.hasPrefix(word) }) { total += 50 }
            else if haystack.contains(word) { total += 10 }
            else { return nil }
        }
        return total
    }

    /// Matching rows, best first; ties keep their original order.
    static func apply(_ rows: [ListRow], query: String) -> [ListRow] {
        rows.enumerated()
            .compactMap { pair in score(pair.element, query: query).map { (pair.offset, $0, pair.element) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
            .map(\.2)
    }

    /// Selection after the list changes or the user presses an arrow key; nil for an empty list.
    static func moveSelection(_ current: Int?, by delta: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return delta >= 0 ? 0 : count - 1 }
        return min(max(current + delta, 0), count - 1)
    }
}

// MARK: - Another app's menu, shown inside MenuStack's dropdown

/// One entry of another app's menu, as MenuStack shows it in its own list.
struct MenuEntry: Identifiable, Sendable {
    /// Indexes from the top of the app's menu down to this entry.
    let path: [Int]
    let title: String
    let enabled: Bool
    let checked: Bool
    let shortcut: String?
    /// The shortcut's key and Accessibility modifier bits, for building a real key equivalent.
    let keyChar: String?
    let keyModifiers: Int
    let isSeparator: Bool
    /// The entries of its submenu, if it has one.
    let children: [MenuEntry]?
    /// The app's real menu entry; nil in tests and for separators.
    let element: AXRef?

    var id: String { path.map(String.init).joined(separator: ".") }
    var isSubmenu: Bool { children != nil }
    var selectable: Bool { !isSeparator && enabled }

    init(path: [Int], title: String, enabled: Bool = true, checked: Bool = false, keyChar: String? = nil,
         keyModifiers: Int = 0, children: [MenuEntry]? = nil, element: AXRef? = nil) {
        self.path = path; self.title = title; self.enabled = enabled; self.checked = checked
        let key = keyChar.flatMap { Self.shortcutText(key: $0, modifiers: keyModifiers) != nil ? $0 : nil }
        self.keyChar = key; self.keyModifiers = keyModifiers
        self.shortcut = key.flatMap { Self.shortcutText(key: $0, modifiers: keyModifiers) }
        self.isSeparator = false; self.children = children; self.element = element
    }

    private init(separatorAt path: [Int]) {
        self.path = path; title = ""; enabled = false; checked = false; shortcut = nil; keyChar = nil; keyModifiers = 0
        isSeparator = true; children = nil; element = nil
    }

    static func separator(path: [Int]) -> MenuEntry { MenuEntry(separatorAt: path) }

    /// Modifier bits as Accessibility reports them (1 shift, 2 option, 4 control, 8 no command) and a key.
    static func shortcutText(key: String, modifiers: Int) -> String? {
        guard key.count == 1, key != " ", key.uppercased().count == 1,
              !"⌘⌥⌃⇧".contains(key) else { return nil }
        var text = ""
        if modifiers & 4 != 0 { text += "⌃" }
        if modifiers & 2 != 0 { text += "⌥" }
        if modifiers & 1 != 0 { text += "⇧" }
        if modifiers & 8 == 0 { text += "⌘" }
        return text + key.uppercased()
    }

    /// Drops leading, trailing and doubled separators.
    /// A copy with nothing to show: no entry has a title (custom views, image-only rows, or nothing readable).
    /// Showing it would be an empty menu, so the app's real menu or window is opened instead.
    static func isBlank(_ entries: [MenuEntry]) -> Bool {
        !entries.contains { entry in
            !entry.isSeparator && (!entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !isBlank(entry.children ?? []))
        }
    }

    static func tidy(_ entries: [MenuEntry]) -> [MenuEntry] {
        var out: [MenuEntry] = []
        for e in entries {
            if e.isSeparator && (out.isEmpty || out.last?.isSeparator == true) { continue }
            out.append(e)
        }
        while out.last?.isSeparator == true { out.removeLast() }
        return out
    }
}

// MARK: - The user's own order for the list

/// Orders the list by keys the user arranged (Command-drag); anything not arranged yet keeps its default place
/// after them. Keys of apps that aren't running stay saved, so they return to their spot later.
enum RowOrder {
    /// `keys` in the saved order first, then the rest in their given order.
    static func apply(_ keys: [String], saved: [String]) -> [String] {
        let rank = Dictionary(saved.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let known = keys.filter { rank[$0] != nil }.sorted { rank[$0]! < rank[$1]! }
        return known + keys.filter { rank[$0] == nil }
    }

    /// The saved order after the list was rearranged to `displayed`: its order, then saved keys not shown now.
    static func merge(displayed: [String], saved: [String]) -> [String] {
        let shown = Set(displayed)
        var seen = Set<String>()
        return (displayed + saved.filter { !shown.contains($0) }).filter { seen.insert($0).inserted }
    }

    /// `keys` with the key at `from` moved to `to` (clamped to `range`, the indexes it may move within).
    static func move(_ keys: [String], from: Int, to: Int, within range: ClosedRange<Int>) -> [String] {
        guard keys.indices.contains(from), range.contains(from) else { return keys }
        var out = keys
        let key = out.remove(at: from)
        out.insert(key, at: min(max(to, range.lowerBound), range.upperBound))
        return out
    }
}

// MARK: - Versions and releases

struct Version: Comparable, Equatable, Sendable, CustomStringConvertible {
    let major: Int, minor: Int, patch: Int

    init?(_ string: String) {
        var s = string.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("v") { s.removeFirst() }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var nums: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.count <= 6, p.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(p) else { return nil }
            nums.append(n)
        }
        major = nums[0]; minor = nums[1]; patch = nums[2]
    }

    static func < (a: Version, b: Version) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }

    var description: String { "\(major).\(minor).\(patch)" }
}

struct ReleaseInfo: Equatable, Sendable {
    let version: Version
    let pageURL: URL
    let zipURL: URL
    let checksumURL: URL
    let signatureURL: URL
}

enum ReleaseCheck {
    static let repo = "runtuck/menustack"
    static let apiURL = URL(string: "https://api.github.com/repos/runtuck/menustack/releases/latest")!
    static let downloadPrefix = "https://github.com/runtuck/menustack/releases/download/"
    static let pagePrefix = "https://github.com/runtuck/menustack/releases/"

    /// Parses GitHub's latest-release JSON. Only accepts a plain vX.Y.Z tag, the two expected asset names and
    /// download links inside this repository's releases.
    static func parse(_ data: Data) -> ReleaseInfo? {
        guard data.count < 2_000_000,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String, tag.hasPrefix("v"),
              let version = Version(tag),
              (json["draft"] as? Bool) != true, (json["prerelease"] as? Bool) != true,
              let page = json["html_url"] as? String, page.hasPrefix(pagePrefix), let pageURL = URL(string: page),
              let assets = json["assets"] as? [[String: Any]]
        else { return nil }
        let zipName = "MenuStack-\(version).zip"
        func url(named name: String) -> URL? {
            guard let asset = assets.first(where: { ($0["name"] as? String) == name }),
                  let link = asset["browser_download_url"] as? String,
                  link == downloadPrefix + "v\(version)/" + name
            else { return nil }
            return URL(string: link)
        }
        guard let zip = url(named: zipName), let sum = url(named: zipName + ".sha256"),
              let sig = url(named: zipName + ".sig") else { return nil }
        return ReleaseInfo(version: version, pageURL: pageURL, zipURL: zip, checksumURL: sum, signatureURL: sig)
    }

    /// The maintainer's release signing key (Ed25519). Updates are only installed when their signature checks
    /// out against it, so a release swapped on GitHub by someone else is refused. See tools/sign_release.swift.
    static let publicKey = "4sGR0ww1itWV2VIs3svXacnpZCHPzrpNET7rIqIULHU="

    /// What a release signature covers: the zip's name (so its version) and its SHA-256.
    static func signedMessage(fileName: String, sha256: String) -> Data {
        Data("menustack-release-v1\n\(fileName)\n\(sha256.lowercased())\n".utf8)
    }

    static func verifySignature(_ signatureText: String, fileName: String, sha256: String, publicKey: String = publicKey) -> Bool {
        guard signatureText.utf8.count < 512,
              let sig = Data(base64Encoded: signatureText.trimmingCharacters(in: .whitespacesAndNewlines)),
              let keyData = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else { return false }
        return key.isValidSignature(sig, for: signedMessage(fileName: fileName, sha256: sha256))
    }

    /// Hosts a download may be redirected to.
    static let allowedHosts: Set<String> = ["github.com", "api.github.com", "objects.githubusercontent.com",
                                            "release-assets.githubusercontent.com"]

    static func isAllowedRedirect(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return allowedHosts.contains(host)
    }

    /// Reads a `shasum -a 256` line ("<64 hex>  MenuStack-1.0.0.zip") and returns the lowercase hash.
    static func checksum(from text: String, fileName: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2 else { continue }
            let hash = parts[0].lowercased()
            let name = parts[1].hasPrefix("*") ? String(parts[1].dropFirst()) : String(parts[1])
            guard name == fileName, hash.count == 64, hash.allSatisfy({ $0.isHexDigit }) else { continue }
            return hash
        }
        return nil
    }

    static func isDue(lastCheck: Date?, now: Date, interval: TimeInterval = 86_400,
                      checkedBy: String? = nil, current: String? = nil) -> Bool {
        guard let lastCheck else { return true }
        // A check made by another version of MenuStack (before an update, or a copy put back) says nothing about
        // this one, so it is checked again.
        if let current, checkedBy != current { return true }
        return now.timeIntervalSince(lastCheck) >= interval || lastCheck > now
    }

    /// What Settings says about the last check while no check is running.
    static func lastResultText(found: String?, current: String, when: String) -> String {
        if let found, let v = Version(found), let c = Version(current), v > c {
            return "MenuStack \(found) was available when last checked \(when)."
        }
        return "Up to date when last checked \(when)."
    }
}

// MARK: - Copying menus

enum MenuCopy {
    /// Whether a menu read over Accessibility can be shown as a copy. A row drawn by the app itself (a custom view:
    /// an untitled item holding a group, slider, swatches) can't be copied, and a copy without it would be missing
    /// choices, so the app's real menu is shown instead.
    static func canCopy(copied: Int, uncopyable: Int, customViews: Int) -> Bool {
        copied > 0 && customViews == 0 && uncopyable <= copied
    }

    /// Where a copied menu's top left goes when it can't hang from MenuStack's icon: under `anchor` (Cocoa screen
    /// coordinates), never above the area under the menu bar and never past the screen's sides.
    static func origin(under anchor: CGRect, menuWidth: CGFloat, visible: CGRect) -> CGPoint {
        let x = min(max(anchor.minX, visible.minX), max(visible.minX, visible.maxX - menuWidth))
        let y = min(anchor.minY, visible.maxY)
        return CGPoint(x: x, y: y)
    }
}

// MARK: - Settings window

enum SettingsFrame {
    /// Fits a window frame inside the visible screen frame: shrunk if larger (down to a usable minimum), then moved
    /// back on screen.
    static func clamp(_ frame: CGRect, to visible: CGRect, minSize: CGSize = CGSize(width: 440, height: 360)) -> CGRect {
        var f = frame
        f.size.width = max(min(f.width, visible.width), min(minSize.width, visible.width))
        f.size.height = max(min(f.height, visible.height), min(minSize.height, visible.height))
        f.origin.x = min(max(f.minX, visible.minX), visible.maxX - f.width)
        f.origin.y = min(max(f.minY, visible.minY), visible.maxY - f.height)
        return f
    }
}

// MARK: - Shortcut presets

struct ShortcutPreset: Equatable, Sendable {
    let id: String
    let label: String
    let keyCode: UInt32      // virtual key code
    let carbonModifiers: UInt32

    // Carbon modifier bits.
    static let cmd: UInt32 = 1 << 8, shift: UInt32 = 1 << 9, option: UInt32 = 1 << 11, control: UInt32 = 1 << 12

    static let all: [ShortcutPreset] = [
        ShortcutPreset(id: "ctrl-opt-cmd-m", label: "⌃⌥⌘M", keyCode: 46, carbonModifiers: control | option | cmd),
        ShortcutPreset(id: "ctrl-opt-cmd-space", label: "⌃⌥⌘Space", keyCode: 49, carbonModifiers: control | option | cmd),
        ShortcutPreset(id: "ctrl-opt-cmd-l", label: "⌃⌥⌘L", keyCode: 37, carbonModifiers: control | option | cmd),
        ShortcutPreset(id: "ctrl-opt-cmd-t", label: "⌃⌥⌘T", keyCode: 17, carbonModifiers: control | option | cmd),
    ]
    static let defaultID = "ctrl-opt-cmd-m"
    static let offID = "off"

    static func preset(id: String) -> ShortcutPreset? { all.first { $0.id == id } }
}
