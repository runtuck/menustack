// Unit tests for Source/Logic.swift. Run with ./build.sh test.

import CryptoKit
import Foundation

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var checks = 0

func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    checks += 1
    if !condition() {
        failures += 1
        print("FAIL line \(line): \(message)")
    }
}

func bundleRef(_ id: String) -> [String: Any] { ["bundle": ["_0": id]] }
func binaryRef(_ path: String) -> [String: Any] { ["adhocBinary": ["_0": ["relative": "file://" + path]]] }

func entry(_ loc: [String: Any], allowed: Bool, items: [[String: Any]], extra: [String: Any] = [:]) -> [String: Any] {
    var e: [String: Any] = ["isAllowed": allowed, "location": loc, "menuItemLocations": items]
    for (k, v) in extra { e[k] = v }
    return e
}

func sample() -> Data {
    let list: [Any] = [
        bundleRef("com.example.clipboard"), entry(bundleRef("com.example.clipboard"), allowed: true, items: [bundleRef("com.example.clipboard")], extra: ["futureField": 42]),
        bundleRef("com.example.wing"), entry(bundleRef("com.example.wing"), allowed: true, items: [bundleRef("com.example.wingHelper")]),
        binaryRef("/Users/me/Applications/Tool.app/Contents/MacOS/Tool"), entry(binaryRef("/Users/me/Applications/Tool.app/Contents/MacOS/Tool"), allowed: false, items: []),
        ["somethingNew": ["_0": 1]], ["isAllowed": true], // a pair we do not understand
        bundleRef("com.example.terminal"), entry(bundleRef("com.example.terminal"), allowed: true, items: [bundleRef("com.example.terminal"), bundleRef("com.example.clipboard")]),
    ]
    return try! PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0)
}

// MARK: AppRef

check(AppRef(plist: bundleRef("a.b")) == .bundle("a.b"), "bundle ref")
check(AppRef(plist: binaryRef("/x/y")) == .binary("/x/y"), "binary ref")
check(AppRef(plist: ["bundle": ["_0": ""]]) == nil, "empty bundle id rejected")
check(AppRef(plist: "nope") == nil, "non-dict rejected")
check(AppRef(plist: ["adhocBinary": ["_0": ["relative": "https://evil/x"]]]) == nil, "non-file URL rejected")
check(AppRef(key: AppRef.bundle("a.b").key) == .bundle("a.b"), "key round trip bundle")
check(AppRef(key: AppRef.binary("/p/q").key) == .binary("/p/q"), "key round trip binary")
check(AppRef(key: "binary:relative/path") == nil, "relative binary key rejected")
check(AppRef(key: "bundle:") == nil, "empty bundle key rejected")
check(AppRef(key: "garbage") == nil, "unknown key rejected")
check(AppRef(plist: binaryRef("/a/b/../c")) == .binary("/a/c"), "binary path standardized")

// MARK: AllowList parsing and matching

do {
    let list = try AllowList(data: sample())
    check(list.entries.count == 4, "four understood entries, got \(list.entries.count)")
    let clip = AppIdentity(bundleID: "com.example.clipboard", executablePath: nil)
    check(list.entryIndices(for: clip) == [1], "own entry wins over another entry listing it")
    let helper = AppIdentity(bundleID: "com.example.wingHelper", executablePath: nil)
    check(list.entryIndices(for: helper) == [3], "helper found via menuItemLocations")
    let tool = AppIdentity(bundleID: nil, executablePath: "/Users/me/Applications/Tool.app/Contents/MacOS/Tool")
    check(list.entryIndices(for: tool) == [5], "ad-hoc binary matched by path")
    check(list.isAllowed(tool) == false, "tool switched off")
    check(list.isAllowed(clip) == true, "clipboard allowed")
    let none = AppIdentity(bundleID: "com.example.unknown", executablePath: "/nope")
    check(list.entryIndices(for: none).isEmpty, "unknown app has no entry")
    check(list.isAllowed(none) == nil, "unknown app: nil allowed state")
    check(list.entryIndex(forKey: .bundle("com.example.wing")) == 3, "entry by key")
} catch { check(false, "sample parses: \(error)") }

do {
    var list = try AllowList(data: sample())
    let original = try PropertyListSerialization.propertyList(from: sample(), format: nil) as! [Any]
    check(list.setAllowed(false, at: [1, 3]), "switching reports change")
    check(!list.setAllowed(false, at: [1]), "no change when already off")
    check(!list.setAllowed(false, at: [0, -1, 999]), "invalid indices ignored")
    let data = try list.encoded()
    let reread = try AllowList(data: data)
    check(reread.entry(at: 1)?.isAllowed == false && reread.entry(at: 3)?.isAllowed == false, "written values read back")
    check(reread.entry(at: 9)?.isAllowed == true, "other entries untouched")
    let raw = try PropertyListSerialization.propertyList(from: data, format: nil) as! [Any]
    check(raw.count == original.count, "same number of elements")
    check((raw[1] as! [String: Any])["futureField"] as? Int == 42, "unknown fields preserved")
    check((raw[6] as? [String: Any])?["somethingNew"] != nil, "unknown pair preserved")
    check(NSDictionary(dictionary: raw[3] as! [String: Any]) == NSDictionary(dictionary: {
        var d = original[3] as! [String: Any]; d["isAllowed"] = false; return d
    }() as [String: Any]), "only isAllowed changed")
    var fmt = PropertyListSerialization.PropertyListFormat.xml
    _ = try PropertyListSerialization.propertyList(from: data, format: &fmt)
    check(fmt == .binary, "written as binary plist")
} catch { check(false, "edit round trip: \(error)") }

do {
    let list: [Any] = [
        bundleRef("a.int"), ["isAllowed": 0, "location": bundleRef("a.int")],
        bundleRef("a.none"), ["location": bundleRef("a.none")],
        bundleRef("a.dup"), entry(bundleRef("a.dup"), allowed: true, items: []),
        bundleRef("a.dup"), entry(bundleRef("a.dup"), allowed: true, items: []),
    ]
    var parsed = try AllowList(data: try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0))
    check(parsed.isAllowed(key: .bundle("a.int")) == false, "integer 0 reads as off")
    check(parsed.isAllowed(key: .bundle("a.none")) == true, "missing isAllowed reads as allowed")
    check(!parsed.setAllowed(true, at: [3]), "allowing an entry with no isAllowed changes nothing")
    check(parsed.entryIndices(forKey: .bundle("a.dup")) == [5, 7], "all duplicate entries found")
    parsed.setAllowed(false, at: parsed.entryIndices(forKey: .bundle("a.dup")))
    check(parsed.isAllowed(key: .bundle("a.dup")) == false, "both duplicates switched")
    parsed.setAllowed(true, at: [1])
    let raw = try PropertyListSerialization.propertyList(from: try parsed.encoded(), format: nil) as! [Any]
    let v = (raw[1] as! [String: Any])["isAllowed"] as! NSNumber
    check(CFGetTypeID(v) != CFBooleanGetTypeID() && v.intValue == 1, "integer type kept")
    check((raw[3] as! [String: Any])["isAllowed"] == nil, "missing key stays missing")
    check(parsed.isAllowed(key: .bundle("nope")) == nil, "unknown key: nil")
} catch { check(false, "type preservation: \(error)") }

do { _ = try AllowList(data: Data("not a plist".utf8)); check(false, "garbage should throw") }
catch { check(error as? AllowListError == .notAPropertyList, "garbage -> notAPropertyList") }
do {
    let odd = try PropertyListSerialization.data(fromPropertyList: [bundleRef("a")], format: .binary, options: 0)
    _ = try AllowList(data: odd); check(false, "odd count should throw")
} catch { check(error as? AllowListError == .unexpectedShape, "odd array -> unexpectedShape") }
do {
    let dict = try PropertyListSerialization.data(fromPropertyList: ["a": 1], format: .binary, options: 0)
    _ = try AllowList(data: dict); check(false, "dict should throw")
} catch { check(error as? AllowListError == .unexpectedShape, "dict -> unexpectedShape") }
do {
    let empty = try PropertyListSerialization.data(fromPropertyList: [Any](), format: .binary, options: 0)
    let list = try AllowList(data: empty)
    check(list.entries.isEmpty, "empty list ok")
} catch { check(false, "empty list parses") }

// MARK: Naming

check(AppNaming.outerAppPath(ofBundlePath: "/Applications/Wing.app/Contents/Library/LoginItems/WingHelper.app") == "/Applications/Wing.app", "outer app of login item")
check(AppNaming.outerAppPath(ofBundlePath: "/Applications/Wing.app") == nil, "plain app has no outer")
check(AppNaming.outerAppPath(ofBundlePath: "/usr/bin/tool") == nil, "no app at all")
check(AppNaming.cleanName("PasswordsMenuBarExtra") == "Passwords", "strip MenuBarExtra")
check(AppNaming.cleanName("ArqMonitor.app") == "Arq", "strip .app and Monitor")
check(AppNaming.cleanName("Helper") == "Helper", "never strip to empty")
check(AppNaming.detail(appName: "Clip", title: "  ", description: "Clip", help: "3 items") == "3 items", "skip blank and app name")
check(AppNaming.detail(appName: "Clip", title: nil, description: nil, help: nil) == nil, "no detail")
check(AppNaming.detail(appName: "X", title: "status item", description: nil, help: nil) == nil, "generic title skipped")
check(AppNaming.detail(appName: "X", title: String(repeating: "a", count: 200), description: nil, help: nil)?.count == 80, "long detail truncated")

// MARK: Filter

let rows = [
    ListRow(id: "1", appName: "Clipboard Keeper", detail: "12 items"),
    ListRow(id: "2", appName: "Weather Dot", detail: "Denver 41°"),
    ListRow(id: "3", appName: "Kéy Caster", detail: nil),
    ListRow(id: "4", appName: "Battery Pal", detail: "Keyboard 80%"),
]
check(Filter.apply(rows, query: "").map(\.id) == ["1", "2", "3", "4"], "empty query keeps order")
check(Filter.apply(rows, query: "   ").count == 4, "whitespace query keeps all")
check(Filter.apply(rows, query: "ke").map(\.id) == ["3", "1", "4"], "name prefix first, then word prefixes in order")
check(Filter.apply(rows, query: "eather").map(\.id) == ["2"], "substring match")
check(Filter.apply(rows, query: "bat 80").map(\.id) == ["4"], "words across name and detail")
check(Filter.apply(rows, query: "KEY CAST").map(\.id) == ["3"], "case and diacritic insensitive, all words")
check(Filter.apply(rows, query: "denver").map(\.id) == ["2"], "matches detail")
check(Filter.apply(rows, query: "zzz").isEmpty, "no match")
check(Filter.moveSelection(nil, by: 1, count: 3) == 0, "first down selects first")
check(Filter.moveSelection(nil, by: -1, count: 3) == 2, "first up selects last")
check(Filter.moveSelection(2, by: 1, count: 3) == 2, "clamped at end")
check(Filter.moveSelection(0, by: -1, count: 3) == 0, "clamped at start")
check(Filter.moveSelection(1, by: 1, count: 0) == nil, "empty list")

// MARK: Versions and releases

check(Version("v1.2.3") == Version("1.2.3"), "v prefix")
check(Version("1.2") == nil && Version("1.2.3.4") == nil && Version("1.x.3") == nil && Version("") == nil, "bad versions")
check(Version("1.10.0")! > Version("1.9.9")!, "numeric compare")
check(Version("1.0.0")! < Version("1.0.1")!, "patch compare")
check(Version("１.0.0") == nil, "non-ASCII digits rejected")
check(Version("1.0.9999999") == nil, "absurd component rejected")

func releaseJSON(tag: String = "v1.2.0", page: String? = nil, zip: String? = nil, extra: [String: Any] = [:]) -> Data {
    let v = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    var json: [String: Any] = [
        "tag_name": tag,
        "html_url": page ?? "https://github.com/runtuck/menustack/releases/tag/\(tag)",
        "draft": false, "prerelease": false,
        "assets": [
            ["name": "MenuStack-\(v).zip", "browser_download_url": zip ?? "https://github.com/runtuck/menustack/releases/download/\(tag)/MenuStack-\(v).zip"],
            ["name": "MenuStack-\(v).zip.sha256", "browser_download_url": "https://github.com/runtuck/menustack/releases/download/\(tag)/MenuStack-\(v).zip.sha256"],
            ["name": "MenuStack-\(v).zip.sig", "browser_download_url": "https://github.com/runtuck/menustack/releases/download/\(tag)/MenuStack-\(v).zip.sig"],
        ],
    ]
    for (k, val) in extra { json[k] = val }
    return try! JSONSerialization.data(withJSONObject: json)
}

let good = ReleaseCheck.parse(releaseJSON())
check(good?.version == Version("1.2.0"), "parses good release")
check(good?.zipURL.absoluteString == "https://github.com/runtuck/menustack/releases/download/v1.2.0/MenuStack-1.2.0.zip", "zip URL")
check(ReleaseCheck.parse(releaseJSON(zip: "https://evil.example/MenuStack-1.2.0.zip")) == nil, "foreign download host rejected")
check(ReleaseCheck.parse(releaseJSON(zip: "https://github.com/someone/menustack/releases/download/v1.2.0/MenuStack-1.2.0.zip")) == nil, "other repo rejected")
check(ReleaseCheck.parse(releaseJSON(page: "https://evil.example/")) == nil, "foreign page rejected")
check(ReleaseCheck.parse(releaseJSON(tag: "1.2.0")) == nil, "tag without v rejected")
check(ReleaseCheck.parse(releaseJSON(tag: "v1.2.0-beta")) == nil, "pre-release tag rejected")
check(ReleaseCheck.parse(releaseJSON(extra: ["prerelease": true])) == nil, "prerelease flag rejected")
check(ReleaseCheck.parse(releaseJSON(extra: ["draft": true])) == nil, "draft rejected")
check(ReleaseCheck.parse(Data("{}".utf8)) == nil, "empty json")
check(ReleaseCheck.parse(Data("[1]".utf8)) == nil, "array json")

do {
    var json = try! JSONSerialization.jsonObject(with: releaseJSON()) as! [String: Any]
    json["assets"] = (json["assets"] as! [[String: Any]]).filter { ($0["name"] as! String).hasSuffix(".sig") == false }
    check(ReleaseCheck.parse(try! JSONSerialization.data(withJSONObject: json)) == nil, "release without signature rejected")
}

// Signatures
do {
    let key = Curve25519.Signing.PrivateKey()
    let pub = key.publicKey.rawRepresentation.base64EncodedString()
    let sha = String(repeating: "0f", count: 32)
    let sig = try! key.signature(for: ReleaseCheck.signedMessage(fileName: "MenuStack-1.2.0.zip", sha256: sha)).base64EncodedString()
    check(ReleaseCheck.verifySignature(sig, fileName: "MenuStack-1.2.0.zip", sha256: sha, publicKey: pub), "valid signature")
    check(ReleaseCheck.verifySignature(sig + "\n", fileName: "MenuStack-1.2.0.zip", sha256: sha.uppercased(), publicKey: pub), "whitespace and case tolerant")
    check(!ReleaseCheck.verifySignature(sig, fileName: "MenuStack-1.1.0.zip", sha256: sha, publicKey: pub), "other file name rejected")
    check(!ReleaseCheck.verifySignature(sig, fileName: "MenuStack-1.2.0.zip", sha256: String(repeating: "1f", count: 32), publicKey: pub), "other hash rejected")
    let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
    check(!ReleaseCheck.verifySignature(sig, fileName: "MenuStack-1.2.0.zip", sha256: sha, publicKey: other), "other key rejected")
    check(!ReleaseCheck.verifySignature("not base64!", fileName: "MenuStack-1.2.0.zip", sha256: sha, publicKey: pub), "garbage rejected")
    check(Data(base64Encoded: ReleaseCheck.publicKey)?.count == 32, "embedded public key is 32 bytes")
}
check(ReleaseCheck.isAllowedRedirect(URL(string: "https://objects.githubusercontent.com/x")), "GitHub asset host allowed")
check(!ReleaseCheck.isAllowedRedirect(URL(string: "http://github.com/x")), "plain http refused")
check(!ReleaseCheck.isAllowedRedirect(URL(string: "https://github.com.evil.example/x")), "look-alike host refused")
check(!ReleaseCheck.isAllowedRedirect(nil), "nil refused")

let hash = String(repeating: "ab", count: 32)
check(ReleaseCheck.checksum(from: "\(hash)  MenuStack-1.2.0.zip\n", fileName: "MenuStack-1.2.0.zip") == hash, "checksum line")
check(ReleaseCheck.checksum(from: "\(hash.uppercased()) *MenuStack-1.2.0.zip", fileName: "MenuStack-1.2.0.zip") == hash, "binary-mode star, uppercase")
check(ReleaseCheck.checksum(from: "\(hash)  Other.zip", fileName: "MenuStack-1.2.0.zip") == nil, "wrong file name")
check(ReleaseCheck.checksum(from: "abc  MenuStack-1.2.0.zip", fileName: "MenuStack-1.2.0.zip") == nil, "short hash")
check(ReleaseCheck.checksum(from: String(repeating: "zz", count: 32) + "  MenuStack-1.2.0.zip", fileName: "MenuStack-1.2.0.zip") == nil, "non-hex")

let now = Date(timeIntervalSince1970: 1_000_000)
check(ReleaseCheck.isDue(lastCheck: nil, now: now), "never checked")
check(!ReleaseCheck.isDue(lastCheck: now.addingTimeInterval(-3600), now: now), "checked an hour ago")
check(ReleaseCheck.isDue(lastCheck: now.addingTimeInterval(-90_000), now: now), "checked yesterday")
check(ReleaseCheck.isDue(lastCheck: now.addingTimeInterval(3600), now: now), "clock went backwards")

// MARK: Shortcuts

check(ShortcutPreset.preset(id: ShortcutPreset.defaultID) != nil, "default preset exists")
check(Set(ShortcutPreset.all.map(\.id)).count == ShortcutPreset.all.count, "preset ids unique")
check(ShortcutPreset.preset(id: "off") == nil, "off is not a preset")

// MARK: Copied app menus

check(MenuEntry.shortcutText(key: "q", modifiers: 0) == "⌘Q", "cmd shortcut")
check(MenuEntry.shortcutText(key: ",", modifiers: 0) == "⌘,", "cmd comma")
check(MenuEntry.shortcutText(key: "k", modifiers: 1 | 2 | 4) == "⌃⌥⇧⌘K", "all modifiers in Mac order")
check(MenuEntry.shortcutText(key: "x", modifiers: 8) == "X", "no command key")
check(MenuEntry.shortcutText(key: "", modifiers: 0) == nil, "empty key")
check(MenuEntry.shortcutText(key: " ", modifiers: 0) == nil, "space key ignored")
check(MenuEntry.shortcutText(key: "ab", modifiers: 0) == nil, "multi-char key ignored")
check(MenuEntry.shortcutText(key: "ß", modifiers: 0) == nil, "key that changes length when uppercased ignored")
check(MenuEntry.shortcutText(key: "⌘", modifiers: 0) == nil, "modifier glyph as key ignored")
let keyed = MenuEntry(path: [0], title: "Quit", keyChar: "q", keyModifiers: 1)
check(keyed.keyChar == "q" && keyed.keyModifiers == 1 && keyed.shortcut == "⇧⌘Q", "entry keeps key and modifiers")
check(MenuEntry(path: [0], title: "X", keyChar: " ").keyChar == nil, "unusable key dropped from entry")

let sep = { (i: Int) in MenuEntry.separator(path: [i]) }
let entry = { (i: Int) in MenuEntry(path: [i], title: "E\(i)") }
let tidied = MenuEntry.tidy([sep(0), entry(1), sep(2), sep(3), entry(4), sep(5)])
check(tidied.map(\.id) == ["1", "2", "4"], "tidy drops leading, doubled and trailing separators")
check(MenuEntry.tidy([sep(0), sep(1)]).isEmpty, "only separators tidy to nothing")
check(MenuEntry.tidy([]).isEmpty, "empty stays empty")
check(sep(0).isSeparator && !sep(0).selectable, "separator not selectable")
check(!MenuEntry(path: [0], title: "Off", enabled: false).selectable, "disabled not selectable")
let nested = MenuEntry(path: [2, 3], title: "Sub", children: [MenuEntry(path: [2, 3, 0], title: "Leaf")])
check(nested.isSubmenu && nested.id == "2.3", "submenu id from path")
check(nested.children?.first?.path == [2, 3, 0], "child path extends parent")
check(!entry(1).isSubmenu && entry(1).element == nil, "plain entry")

// MARK: List order

check(RowOrder.apply(["a", "b", "c"], saved: []) == ["a", "b", "c"], "no saved order keeps default")
check(RowOrder.apply(["a", "b", "c"], saved: ["c", "a"]) == ["c", "a", "b"], "saved first, new ones after")
check(RowOrder.apply(["a", "b"], saved: ["z", "b", "y", "a"]) == ["b", "a"], "saved keys not running are skipped")
check(RowOrder.apply(["a", "b"], saved: ["b", "b", "a"]) == ["b", "a"], "duplicate saved keys tolerated")
check(RowOrder.apply([], saved: ["a"]).isEmpty, "empty list")
check(RowOrder.merge(displayed: ["b", "a"], saved: ["a", "z", "b"]) == ["b", "a", "z"], "merge keeps keys of apps not running")
check(RowOrder.merge(displayed: ["a", "a"], saved: []) == ["a"], "merge removes duplicates")
check(RowOrder.move(["a", "b", "c", "d"], from: 0, to: 2, within: 0...3) == ["b", "c", "a", "d"], "move down")
check(RowOrder.move(["a", "b", "c", "d"], from: 3, to: 1, within: 0...3) == ["a", "d", "b", "c"], "move up")
check(RowOrder.move(["a", "b", "c", "d"], from: 1, to: 9, within: 0...2) == ["a", "c", "b", "d"], "move clamped to its section")
check(RowOrder.move(["a", "b", "c", "d"], from: 3, to: 0, within: 0...2) == ["a", "b", "c", "d"], "row outside section can't move")
check(RowOrder.move(["a"], from: 5, to: 0, within: 0...0) == ["a"], "bad index ignored")

// MARK: MenuStack never hides itself

do {
    let list = try AllowList(data: sample())
    let tool = AppIdentity(bundleID: nil, executablePath: "/Users/me/Applications/Tool.app/Contents/MacOS/Tool")
    let toolKey = AppRef.binary("/Users/me/Applications/Tool.app/Contents/MacOS/Tool").key
    let mine = list.ownEntries(tool)
    check(mine.keys == [toolKey] && mine.switchedOff == [toolKey], "own switched-off entry is found to switch back on")
    let clip = AppIdentity(bundleID: "com.example.clipboard", executablePath: nil)
    let clipOwn = list.ownEntries(clip)
    check(clipOwn.keys == [AppRef.bundle("com.example.clipboard").key] && clipOwn.switchedOff.isEmpty,
          "allowed own entry left alone; another app's entry that lists it is not touched")
    let helper = AppIdentity(bundleID: "com.example.wingHelper", executablePath: nil)
    check(list.ownEntries(helper).keys.isEmpty, "no own entry: nothing of another app's is switched")
} catch { check(false, "sample parses: \(error)") }

// MARK: Update check across versions

do {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let recent = now.addingTimeInterval(-600)
    check(!ReleaseCheck.isDue(lastCheck: recent, now: now, checkedBy: "1.0.1", current: "1.0.1"), "recent check by this version: not due")
    check(ReleaseCheck.isDue(lastCheck: recent, now: now, checkedBy: "1.0.2", current: "1.0.1"), "check made by another version: due")
    check(ReleaseCheck.isDue(lastCheck: recent, now: now, checkedBy: nil, current: "1.0.1"), "check from before versions were stored: due")
    check(ReleaseCheck.isDue(lastCheck: now.addingTimeInterval(-90_000), now: now, checkedBy: "1.0.1", current: "1.0.1"), "a day old: due")
    check(ReleaseCheck.lastResultText(found: "1.0.2", current: "1.0.1", when: "now").contains("1.0.2 was available"), "last result names the newer version")
    check(ReleaseCheck.lastResultText(found: "1.0.1", current: "1.0.1", when: "now").hasPrefix("Up to date"), "last result up to date")
    check(ReleaseCheck.lastResultText(found: nil, current: "1.0.1", when: "now").hasPrefix("Up to date"), "no release found: up to date")
}

// MARK: Settings window fits the screen

do {
    let screen = CGRect(x: 0, y: 0, width: 1800, height: 1130)
    let tall = SettingsFrame.clamp(CGRect(x: 650, y: -20, width: 500, height: 1300), to: screen)
    check(tall.height == 1130 && tall.minY == 0 && tall.maxY <= screen.maxY, "too tall: shrunk to the screen")
    let off = SettingsFrame.clamp(CGRect(x: 1700, y: 900, width: 500, height: 640), to: screen)
    check(off.maxX == 1800 && off.maxY == 1130 && off.size == CGSize(width: 500, height: 640), "off the edge: moved back, size kept")
    let fine = CGRect(x: 100, y: 100, width: 500, height: 640)
    check(SettingsFrame.clamp(fine, to: screen) == fine, "fitting frame unchanged")
    let tiny = SettingsFrame.clamp(CGRect(x: 0, y: 0, width: 100, height: 100), to: screen)
    check(tiny.size == CGSize(width: 440, height: 360), "never smaller than usable")
    let second = CGRect(x: 1800, y: 0, width: 1440, height: 875)
    let moved = SettingsFrame.clamp(CGRect(x: 100, y: 100, width: 500, height: 640), to: second)
    check(second.contains(moved), "frame from another screen moved onto this one")
}

// MARK: Menus with rows the app draws itself

check(MenuCopy.canCopy(copied: 10, uncopyable: 0, customViews: 0), "plain menu is copied")
check(MenuCopy.canCopy(copied: 10, uncopyable: 2, customViews: 0), "a few odd rows still copy")
check(!MenuCopy.canCopy(copied: 10, uncopyable: 2, customViews: 2), "custom-drawn rows (color swatches, sliders): real menu instead")
check(!MenuCopy.canCopy(copied: 2, uncopyable: 3, customViews: 0), "mostly uncopyable: real menu")
check(!MenuCopy.canCopy(copied: 0, uncopyable: 0, customViews: 0), "empty: real menu")

do {
    let visible = CGRect(x: 0, y: 0, width: 1800, height: 1130)
    let under = MenuCopy.origin(under: CGRect(x: 1400, y: 1126, width: 24, height: 0), menuWidth: 260, visible: visible)
    check(under == CGPoint(x: 1400, y: 1126), "copied menu hangs right under the icon")
    let high = MenuCopy.origin(under: CGRect(x: 1400, y: 1150, width: 24, height: 0), menuWidth: 260, visible: visible)
    check(high.y == 1130, "never starts inside the menu bar (that adds scroll arrows)")
    let edge = MenuCopy.origin(under: CGRect(x: 1700, y: 1126, width: 24, height: 0), menuWidth: 260, visible: visible)
    check(edge.x == 1540, "kept inside the screen's right edge")
    let left = MenuCopy.origin(under: CGRect(x: -30, y: 1126, width: 24, height: 0), menuWidth: 260, visible: visible)
    check(left.x == 0, "kept inside the screen's left edge")
}

// MARK: Blank menu copies

do {
    let blankRow = MenuEntry(path: [0], title: "", enabled: true, checked: false, keyChar: nil, keyModifiers: 0, children: nil, element: nil)
    let spaces = MenuEntry(path: [1], title: "  ", enabled: true, checked: false, keyChar: nil, keyModifiers: 0, children: nil, element: nil)
    let titled = MenuEntry(path: [2], title: "Quit", enabled: true, checked: false, keyChar: nil, keyModifiers: 0, children: nil, element: nil)
    let emptySub = MenuEntry(path: [3], title: "", enabled: true, checked: false, keyChar: nil, keyModifiers: 0, children: [blankRow], element: nil)
    let fullSub = MenuEntry(path: [4], title: "", enabled: true, checked: false, keyChar: nil, keyModifiers: 0, children: [titled], element: nil)
    check(MenuEntry.isBlank([]), "no entries is blank")
    check(MenuEntry.isBlank([blankRow, .separator(path: [9]), spaces]), "untitled custom rows and separators are blank")
    check(MenuEntry.isBlank([emptySub]), "an untitled submenu of blanks is blank")
    check(!MenuEntry.isBlank([blankRow, titled]), "one titled entry is enough")
    check(!MenuEntry.isBlank([fullSub]), "a titled entry inside a submenu counts")
    check(!MenuEntry.isBlank([MenuEntry(path: [5], title: "Pause", enabled: false, checked: false, keyChar: nil, keyModifiers: 0, children: nil, element: nil)]),
          "a disabled titled entry still shows something")
}

// MARK: Windows never open over full-screen apps (a check of the source)

do {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Source")
    let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    check(files.contains("main.swift"), "found the sources")
    for file in files where file.hasSuffix(".swift") {
        let text = (try? String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)) ?? ""
        let floating = text.contains("canJoinAllSpaces") || text.contains("fullScreenAuxiliary")
        // Only the drop-down list (a menu bar menu, like any other) may float over full-screen apps.
        check(!floating || file == "Panel.swift", "\(file): no window floats over full-screen apps")
        check(!text.contains(".floating") && !text.contains(".statusBar") && !text.contains(".modalPanel") || file == "Panel.swift",
              "\(file): no raised window level")
        if file == "Panel.swift" {
            check(text.components(separatedBy: "fullScreenAuxiliary").count == 2, "Panel.swift: only the drop-down floats")
        }
        check(!text.contains("NSAlert"), "\(file): no free-floating alerts")
    }
    let main = (try? String(contentsOf: dir.appendingPathComponent("main.swift"), encoding: .utf8)) ?? ""
    check(main.contains("window.level = .normal") && main.contains(".fullScreenNone"), "Settings is a normal window")
    check(main.contains("statusItem.isVisible = true") && main.contains("statusItem.behavior = []"),
          "MenuStack's icon is shown at every launch and can't be dragged out of the menu bar")
    check(main.contains("host.sizingOptions = []") && main.contains("SettingsFrame.clamp"), "Settings fits the screen")
    let model = (try? String(contentsOf: dir.appendingPathComponent("Model.swift"), encoding: .utf8)) ?? ""
    check(model.contains("list.ownEntries(Self.me)") && model.contains("hiddenKeys.subtract(own.keys)"),
          "enforce keeps MenuStack's own icon switched on")
    check(main.contains("statusItem.menu = menu") && main.contains("model.showMenu ="), "copied menus hang from MenuStack's icon")
    let mirror = (try? String(contentsOf: dir.appendingPathComponent("Mirror.swift"), encoding: .utf8)) ?? ""
    check(mirror.contains("MenuCopy.canCopy(") && mirror.contains("customViews += 1"), "custom-drawn rows are counted, never dropped silently")
    let store = (try? String(contentsOf: dir.appendingPathComponent("AllowListStore.swift"), encoding: .utf8)) ?? ""
    check(store.contains("beginSheetModal(for: window"), "the Open panel is a sheet on Settings")
}

print("\(checks - failures)/\(checks) checks passed")
exit(failures == 0 ? 0 : 1)
