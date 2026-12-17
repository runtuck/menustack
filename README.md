# MenuStack

**Stop losing menu bar icons behind the notch.** MenuStack hides the menu bar icons you choose and keeps them in a tidy vertical list under one icon. Click it (or press a shortcut), pick an app, and that app's own menu opens in the list's place.

Built for smaller screens and notched MacBooks. Menu bar hiders that collapse icons sideways still need room in the bar, so on a 13 or 14 inch MacBook the icons they reveal end up behind the notch, where you can't see or click them. MenuStack drops them down in a list instead, so every icon is reachable on any screen, notch or not.

Free, open source, no account, nothing leaves your Mac.

Watch the demo video: https://youtu.be/JyRxzQ4vtpA

![MenuStack's list of hidden menu bar icons, dropped down from the menu bar](docs/screenshot.png)

## Download

Get the latest `MenuStack-x.y.z.zip` from [Releases](https://github.com/runtuck/menustack/releases). It is a universal app for Apple silicon and Intel Macs and needs **macOS 26 Tahoe or later** (the menu bar list MenuStack uses arrived in macOS 26).

To check the download, compare its checksum with the `.sha256` file on the release page:

```sh
shasum -a 256 ~/Downloads/MenuStack-1.0.0.zip
```

## Install

1. Unzip it and drag **MenuStack.app** into your **Applications** folder.
2. Open it. The first time, macOS says it "can't be verified". That is expected: MenuStack is free and is not notarized by Apple. Click **Done**.
3. Open **System Settings > Privacy & Security**, scroll down to the message about MenuStack, and click **Open Anyway**. Confirm with your password or Touch ID, then click **Open**.

You only do this once per download. Prefer Terminal? This removes the download quarantine flag instead:

```sh
xattr -dr com.apple.quarantine /Applications/MenuStack.app
```

## Set up (two permissions)

The MenuStack window opens on first launch and walks you through both.

1. **Accessibility.** Click **Open Accessibility Settings** and switch MenuStack on. MenuStack uses it to read menu bar items (their titles and status) and to open their menus.
2. **The menu bar list.** Click **Choose File…**. MenuStack opens an Open panel on the right folder; select `group.com.apple.controlcenter.plist` and click **Allow**. This is the file behind **System Settings > Menu Bar > Allow in the Menu Bar**. macOS lets MenuStack read and write that one file and nothing else in its folder.

MenuStack does **not** need Screen Recording, Input Monitoring or Full Disk Access.

**Updates keep the permission.** Every MenuStack release is signed with the same runtuck certificate, so macOS keeps the Accessibility switch on across updates. The in-app updater refuses any download signed with a different certificate. If MenuStack ever says it needs Accessibility while its switch is already on, select MenuStack in **System Settings > Privacy & Security > Accessibility**, remove it with **−**, then add it again.

## Use

- In the MenuStack window, under **Hide these apps' icons**, switch on each app whose icon you want out of the menu bar. Its icon leaves the bar right away.
- Click the MenuStack icon, or press **Control-Option-Command-M** (⌃⌥⌘M), to drop down the list of hidden items.

| In the list | What happens |
| --- | --- |
| Type | Filter by app name or the item's status text |
| Up / Down | Move the selection |
| Return or click | Open the item's menu (or popover) |
| Control-Return, right-click or Control-click | Open the item's secondary menu, if it has one |
| Command-drag a row | Move it; the list keeps your order |
| Command-Option-Up / Down | Move the selected row |
| Esc | Clear the filter, then close |
| Command-Comma | Open Settings |

Right-click the MenuStack icon for **Settings…**, **Check for Updates…**, **Restore All Icons** and **Quit**.

Settings also has: **Reset List Order** (back to name order), the shortcut (four choices or none), **Open at login**, and **Also list icons still in the menu bar** (shown in their own section, handy when the notch hides some of them).

**Quitting MenuStack puts every icon it hid back** in the menu bar. It hides them again the next time it starts. **Restore All Icons** puts them back and clears your choices.

### How opening works

Click an item and its app's menu takes the list's place, at the same spot under the MenuStack icon, as a normal Mac menu with its usual submenus, checkmarks and shortcuts. MenuStack reads the menu over Accessibility (the same way VoiceOver does) and, when you pick an entry, clicks that entry in the app's real menu. Click outside or press Esc to close it; click the MenuStack icon again for the list. Popovers and panels can't be copied, so they open as the app draws them, moved under the MenuStack icon where the app allows it. If an item does not respond while hidden, MenuStack shows it for a moment, opens it, and hides it again, so you may see the icon blink in.

## Updates

MenuStack checks GitHub for a newer release once a day. When one is out, the list shows an **Update to x.y.z** button and the menu bar icon's right-click menu has **Update to x.y.z…**: one click installs it. **Settings > Updates** shows your version, **Check for Updates**, and the update's progress. Updating downloads the release zip from GitHub and only installs it if it matches the release's SHA-256 checksum **and** that checksum carries the maintainer's Ed25519 signature (the public key is built into MenuStack), so a file swapped on GitHub by someone else is refused. It then checks the bundle id, version and code signature, swaps the new app in and reopens. If any check fails nothing is changed. Switch off **Check for updates automatically** to stop the daily check.

## Uninstall

1. Right-click the MenuStack icon and choose **Restore All Icons**, then **Quit MenuStack**. (Quitting alone also brings the icons back.)
2. If you turned on **Open at login**, turn it off first (or remove MenuStack in **System Settings > General > Login Items**).
3. Drag MenuStack.app from Applications to the Trash.
4. Optional: remove MenuStack from **System Settings > Privacy & Security > Accessibility**, and delete its settings:

```sh
defaults delete io.github.runtuck.menustack
```

If an icon is still missing after that (for example because MenuStack was force quit), switch its app back on in **System Settings > Menu Bar > Allow in the Menu Bar**.

## Privacy

- **The update check is the only network access.** Once a day (or when you click **Check for Updates**) MenuStack asks `api.github.com` for the latest release of `runtuck/menustack`. No cookies, no identifiers, nothing about you or your Mac is sent beyond the request itself. Updates are only downloaded when you click **Update**. Switch the daily check off in Settings.
- No account, no analytics, no telemetry, no logs.
- MenuStack reads menu bar item titles over Accessibility only to show them in its list. It never captures your screen and never records keystrokes; its shortcut is a standard system hot key.
- It changes nothing but the **Allow in the Menu Bar** switches of the apps you pick.
- Its preferences are ordinary user defaults, so any program running as you could edit the list of apps to hide. MenuStack can still only flip the Allow in the Menu Bar switches, nothing else.
- It is built with the hardened runtime, so other programs can't inject code into it to borrow its Accessibility permission.
- It saves only its own preferences (`io.github.runtuck.menustack`): the apps you hide, the ones it switched off, your shortcut and options, a bookmark for the menu bar list file, and the time of the last update check.

## Limitations

- macOS 26 or later. The menu bar list does not exist on earlier versions.
- App icons only. System items (Wi-Fi, Sound, Battery, the clock, Control Center) are not hidden by MenuStack; turn those off under **System Settings > Menu Bar**.
- An app shows up under **Hide these apps' icons** once macOS has listed it in **Allow in the Menu Bar**, which normally happens as soon as its icon appears.
- Some apps share one switch between an app and its helper, so their icons hide and come back together.
- Menus with custom content (sliders, graphs, large custom views) can't be copied, and some popovers won't move; those open where the app places them. Some apps build their menu only as it opens; for those the app's real menu may flash for a split second at the icon's usual spot before MenuStack's copy appears. Copied menus show checkmarks and shortcuts but not item icons.
- A few items ignore Accessibility and open only on a real mouse click (for example some SwiftUI window-style menu bar extras). MenuStack shows those for a moment; if they still don't open, click the icon while it is shown, or keep that app visible.
- Rows show the owning app's icon, not the item's live artwork, because reading that would need Screen Recording.
- If MenuStack is force quit or crashes, icons it hid stay hidden until you open MenuStack again (and quit it), or switch them back on in System Settings.

## Build from source

You need Xcode 26 or later (or its Command Line Tools with the macOS 26 SDK). From the repository root:

```sh
./build.sh            # build for this Mac: build/MenuStack.app
./build.sh install    # build and copy to ~/Applications
./build.sh test       # run the unit tests
./build.sh release    # universal build: dist/MenuStack-<version>.zip, .sha256 and .sig
./build.sh snapshot   # render the real views with demo data to docs/snapshots (offscreen)
```

The app is a small Swift 6 program with no dependencies:

- `Source/main.swift`: menu bar icon, panel, settings window, signals
- `Source/Model.swift`: which apps are hidden, the rows, opening items
- `Source/MenuBar.swift`: reading and pressing items over Accessibility, watching for their menus
- `Source/AllowListStore.swift`: access to the Allow in the Menu Bar list (Open panel, bookmark, CFPreferences)
- `Source/Panel.swift`, `Source/Settings.swift`: the SwiftUI views
- `Source/Updater.swift`: the update check and in-place update
- `Source/Logic.swift`: the list format, matching, filtering, versions and release checks (unit tested in `Tests/main.swift`)

Releases are built and signed on the maintainer's Mac with `./build.sh release` (a self-signed code signing certificate kept from release to release, so Accessibility stays granted across updates, plus the update signature made by `tools/sign_release.swift`) and uploaded by hand. The GitHub workflow (`.github/workflows/release.yml`) only runs the tests and checks the published zip against its checksum; it never uploads anything. Releases use the hardened runtime and are not notarized. A build of your own runs fine (ad-hoc signed when you don't have the certificate), but its updater will only install official signed releases.

## Credits

The idea of hiding icons through macOS's own Allow in the Menu Bar list, rather than pushing them off screen, is documented by the MIT-licensed project [Chest](https://github.com/boringbar/chest). MenuStack's code is its own.

## License

MIT. See [LICENSE](LICENSE).

MenuStack is an independent project and is not affiliated with or endorsed by Apple. macOS and Mac are trademarks of Apple Inc.
