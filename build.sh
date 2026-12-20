#!/bin/zsh
# Builds MenuStack.app. Needs the Xcode Command Line Tools.
#
#   ./build.sh            build for this Mac: build/MenuStack.app
#   ./build.sh install    build for this Mac and install to ~/Applications
#   ./build.sh release    universal build (Apple silicon + Intel), no install:
#                         dist/MenuStack-<version>.zip, its .sha256 and .sig
#   ./build.sh test       run the unit tests
#   ./build.sh snapshot   render the real views with demo data to docs/snapshots (offscreen)
#
# The app is ad-hoc signed only. It is not notarized.
set -euo pipefail
cd "$(dirname "$0")"

VERSION=1.0.3
BUILD=4
MIN_MACOS=26.0
MODE=${1:-build}
SOURCES=(Source/Logic.swift Source/MenuBar.swift Source/AllowListStore.swift Source/Model.swift Source/Mirror.swift Source/Hotkey.swift Source/Updater.swift Source/Panel.swift Source/Settings.swift Source/main.swift)
FRAMEWORKS=(-framework AppKit -framework SwiftUI -framework Carbon -framework ServiceManagement -framework ApplicationServices -framework CryptoKit)

run_tests() {
    mkdir -p build
    swiftc -swift-version 6 -o build/logic-tests Source/Logic.swift Tests/main.swift
    ./build/logic-tests
}

compile() { # $1 = arch, $2 = output
    swiftc -swift-version 6 -O -target "$1-apple-macos$MIN_MACOS" -o "$2" "${SOURCES[@]}" "${FRAMEWORKS[@]}"
}

make_app() { # $@ = arches
    local app=build/MenuStack.app
    rm -rf "$app" build/AppIcon.iconset
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/AppIcon.iconset

    local bins=()
    for arch in "$@"; do
        compile "$arch" "build/MenuStack-$arch"
        bins+=("build/MenuStack-$arch")
    done
    lipo -create "${bins[@]}" -output "$app/Contents/MacOS/MenuStack"

    # App icon from Source/icon.png (regenerate it with: swift tools/make_icon.swift Source/icon.png)
    for s in 16 32 128 256 512; do
        sips -z $s $s Source/icon.png --out build/AppIcon.iconset/icon_${s}x${s}.png >/dev/null
        sips -z $((s*2)) $((s*2)) Source/icon.png --out build/AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null
    done
    iconutil -c icns build/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"

    cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>MenuStack</string>
    <key>CFBundleDisplayName</key><string>MenuStack</string>
    <key>CFBundleIdentifier</key><string>io.github.runtuck.menustack</string>
    <key>CFBundleExecutable</key><string>MenuStack</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>NSHumanReadableCopyright</key><string>MIT License</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
    plutil -lint "$app/Contents/Info.plist" >/dev/null

    # Ad-hoc signature only (no Apple Developer account).
    # Hardened runtime: blocks code injection (DYLD_INSERT_LIBRARIES) into a process holding Accessibility.
    # Sign with the stable runtuck identity when it is on this Mac, so macOS keeps the Accessibility grant
    # across versions (an ad-hoc signature changes with every build and macOS then asks again).
    local kc="${MENUSTACK_SIGN_KEYCHAIN:-$HOME/.config/runtuck/menustack-codesign/signing.keychain-db}"
    local id="${MENUSTACK_SIGN_IDENTITY:-0A30C27334640037681CEE9482D54684E53643A4}"
    if [[ -f "$kc" && -f "$(dirname "$kc")/keychain.pass" ]]; then
        security unlock-keychain -p "$(cat "$(dirname "$kc")/keychain.pass")" "$kc"
        local old; old=(${(f)"$(security list-keychains -d user | tr -d '"' | sed 's/^ *//')"})
        security list-keychains -d user -s "${old[@]}" "$kc"
        codesign --force --options runtime --keychain "$kc" --sign "$id" "$app" || { security list-keychains -d user -s "${old[@]}"; exit 1; }
        security list-keychains -d user -s "${old[@]}"
    else
        echo "note: signing ad-hoc (no runtuck signing identity found)"
        codesign --force --options runtime --sign - "$app"
    fi
    codesign --verify --strict "$app"
}

case "$MODE" in
    test)
        run_tests
        ;;
    release)
        run_tests
        make_app arm64 x86_64
        mkdir -p dist
        zip="dist/MenuStack-$VERSION.zip"
        rm -f "$zip" "$zip.sha256"
        ditto -c -k --keepParent build/MenuStack.app "$zip"
        (cd dist && shasum -a 256 "MenuStack-$VERSION.zip" > "MenuStack-$VERSION.zip.sha256")
        # Sign the hash for the in-app updater (key: $MENUSTACK_SIGNING_KEY or ~/.config/runtuck/menustack-signing.key).
        rm -f "$zip.sig"
        if [ -n "${MENUSTACK_SIGNING_KEY:-}" ] || [ -f ~/.config/runtuck/menustack-signing.key ]; then
            swift tools/sign_release.swift sign "$zip" "$(cut -d' ' -f1 "$zip.sha256")"
        else
            echo "No signing key: built without $zip.sig (the in-app updater will refuse this release)." >&2
        fi
        lipo -archs build/MenuStack.app/Contents/MacOS/MenuStack
        cat "$zip.sha256"
        ;;
    snapshot)
        # Demo-data renders of the real views for docs and the video. Offscreen; never shipped.
        mkdir -p build
        swiftc -swift-version 6 -D SNAPSHOT -target "$(uname -m)-apple-macos$MIN_MACOS" -o build/menustack-snapshot \
            "${SOURCES[@]}" Source/Snapshot.swift "${FRAMEWORKS[@]}"
        MENUSTACK_SNAPSHOT_DIR="${2:-docs/snapshots}" ./build/menustack-snapshot
        ;;
    build)
        make_app "$(uname -m)"
        echo "Built build/MenuStack.app"
        ;;
    install)
        make_app "$(uname -m)"
        mkdir -p ~/Applications
        rm -rf ~/Applications/MenuStack.app
        cp -R build/MenuStack.app ~/Applications/
        echo "Installed ~/Applications/MenuStack.app"
        ;;
    *)
        echo "usage: ./build.sh [build|install|release|test|snapshot [dir]]" >&2
        exit 2
        ;;
esac
