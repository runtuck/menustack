# MenuStack spec (v1.0)

**One line:** a menu, not a bar. MenuStack hides the menu bar icons you choose and lists them in a vertical
drop-down under its own icon, one row per item, so a crowded or notched menu bar stays clean.

## Goals
- Click the MenuStack icon (or press the global shortcut, default Control-Option-Command-M): a panel drops down
  with one row per hidden item: the owning app's icon, its name, and the item's title or status when
  Accessibility provides it.
- Type to filter. Up/Down to move, Return to open the item's menu, Control-Return (or right-click) for its
  secondary menu, Escape to close.
- Settings: pick which apps' items to hide (switches), shortcut, launch at login, "also list items still in the
  menu bar", update checks, Restore All.
- Quitting MenuStack or choosing Restore All puts every icon it hid back.
- Notch-friendly: the list is MenuStack's own panel, never squeezed by the notch.

## How (macOS 26 and later)
- **Discover:** every running app's `AXExtrasMenuBar` children over Accessibility (title, description, help,
  frame). App name and icon from `NSRunningApplication`; helpers inside another app's bundle show as that app.
- **Hide:** System Settings > Menu Bar > Allow in the Menu Bar. The list is `trackedApplications` in
  `~/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter.plist`.
  The user grants that one file once in an Open panel. MenuStack only flips `isAllowed` on existing entries
  and writes everything else back untouched. The clock, Focus and the camera/microphone indicators keep working.
  (Approach documented by the MIT project Chest; MenuStack's code is original.)
- **Open:** `AXPress` (primary) or `AXShowMenu` (secondary) on the item. If nothing opens, MenuStack allows the
  item for a moment, presses it, and hides it again once its menu closes.

## Permissions and privacy
- Accessibility (required). The Menu Bar list file (required to hide; without it MenuStack still lists items).
- No Screen Recording, no accounts, no telemetry. The only network request is the update check to GitHub
  Releases for runtuck/menustack: once a day, disclosed in Settings and the README, and switchable off.
- Updates are installed only if the zip matches its SHA-256 and that hash carries the maintainer's Ed25519
  signature; the app is built with the hardened runtime.

## Non-goals (v1)
System items (Wi-Fi, Sound, clock), item artwork captured from the screen, drag to reorder, per-display rules.

## Quality bar
Unit tests for allow-list parsing/editing, item matching, filtering, version and release validation. Real-run
checks: 20+ items, notch, app quit/relaunch, permission revoked, multiple displays, dark mode.
