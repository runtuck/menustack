# Changelog

## 1.0.4

- Fixed: an app's menu opened from the list could show a scroll arrow with its top cut off. Copied menus now hang from the MenuStack icon the way the system places any menu bar menu, fully on screen.
- Fixed: menus with rows the app draws itself (color swatches, sliders) were copied without those rows, so choices went missing (ScreenInk's Color and Thickness, for example). MenuStack now opens the app's real menu for these, under the app's icon shown for a moment, instead of an incomplete copy.

## 1.0.3

- MenuStack never hides its own icon. If its switch in System Settings › Menu Bar › Allow in the Menu Bar is turned off, MenuStack turns it back on, and its icon is shown again at every launch, including after an update.
- Settings opens at a comfortable size that fits your screen and scrolls inside, instead of growing to the full screen height. It remembers the size you leave it at.
- Settings shows the result of the last update check ("Up to date" or which version is out), and checks again when the last check was made by a different version of MenuStack.
- The README's checksum example works for any version.

## 1.0.2

- Fixed: apps whose menu bar icon opens a panel of their own (Lidlog, for example) could open as a small empty box under the MenuStack icon. A hidden icon sits off screen, and such apps size their panel to fit there. MenuStack now closes that squeezed panel and shows the icon for a moment instead, so the app opens its panel at full size, then moves it under the MenuStack icon.
- A menu MenuStack can't read anything from (only custom drawn rows) is no longer copied as an empty menu; the app's own menu opens instead.

## 1.0.1

- Easier updates: when a new version is out, the list shows an Update button, and the menu bar icon's right-click menu has Update to (version). One click downloads, checks and installs it; Settings shows the progress.
- The Open panel for the menu bar list now opens as a sheet on the Settings window, so it can never cover a full-screen app.
- Setup steps say in one line why each permission is needed, and MenuStack's yellow marks its own controls (setup steps, the update button).

## 1.0.0

First public release.

- Hide any app's menu bar icon with a switch in Settings. MenuStack uses macOS's own Allow in the Menu Bar list, so the clock, Control Center, Focus and the camera and microphone indicators keep working.
- Click the MenuStack icon (or press Control-Option-Command-M) for a vertical list of your hidden icons: app icon, name and the item's own status where the app provides it.
- Type to filter. Up and Down to move, Return to open the item's menu, Control-Return or right-click for its secondary menu, Esc to close.
- Click an item and its app's own menu replaces the list at the same spot, as a native menu with its submenus and shortcuts. The MenuStack icon turns into that app's icon while its menu is open.
- Arrange the list: hold Command and drag rows, or press Command-Option-Up/Down. Your order is kept; Reset List Order in Settings goes back to name order.
- Optionally list the icons still in the menu bar too, in their own section.
- Quitting, or Restore All Icons, puts every icon MenuStack hid back.
- Guided setup for the two permissions (Accessibility and the menu bar list file), with clear help when macOS forgets them after an update.
- Update checks against GitHub Releases (once a day, can be turned off), with one-click update that verifies the download's checksum.
- Open at login, a choice of keyboard shortcuts, light and dark mode.
