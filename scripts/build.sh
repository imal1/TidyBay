#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
export CARGO_TARGET_DIR="$PWD/target"

name="$(cat app-name)"
if [[ -z "$name" || "$name" == */* || "$name" == *:* || "$name" == *$'\n'* ]]; then
    echo "应用名称无效" >&2
    exit 1
fi
./scripts/prepare-sparkle.sh
mkdir -p dist
build="$(mktemp -d "$PWD/dist/build.XXXXXXXX")"
trap 'rm -rf "$build"' EXIT
app="$build/$name.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
ditto target/sparkle/Sparkle.framework "$app/Contents/Frameworks/Sparkle.framework"
install -m 644 target/sparkle/LICENSE "$app/Contents/Resources/Sparkle-LICENSE.txt"
cargo build --release --locked -p desktop-bridge
xcrun swiftc -O -whole-module-optimization -parse-as-library -swift-version 5 \
    -target "$(uname -m)-apple-macosx$MACOSX_DEPLOYMENT_TARGET" \
    -import-objc-header macos/Bridge.h macos/Platform/*.swift macos/Disk/*.swift macos/Uninstall/*.swift macos/Maintenance/*.swift macos/Tools/*.swift \
    -F target/sparkle -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks -Xlinker -S \
    -L target/release -ldesktop_bridge -o "$app/Contents/MacOS/$name"
plist="$app/Contents/Info.plist"
cp macos/Info.plist "$plist"
plutil -insert CFBundleDisplayName -string "$name" "$plist"
plutil -insert CFBundleName -string "$name" "$plist"
plutil -insert CFBundleExecutable -string "$name" "$plist"

# Icon Composer needs Xcode 26. Older toolchains use the exported catalog.
design="$PWD/docs/design/TidyBay-AppIcon"
icons="$design/Compiled"
if [[ "$(xcodebuild -version 2>/dev/null | awk '/^Xcode / {print int($2)}')" -ge 26 ]]; then
    icons="$build/icons"
    mkdir "$icons"
    xcrun actool "$design/AppIcon.icon" --compile "$icons" --platform macosx --target-device mac \
        --minimum-deployment-target "$MACOSX_DEPLOYMENT_TARGET" --app-icon AppIcon \
        --output-partial-info-plist "$icons/IconInfo.plist" --output-format human-readable-text
fi
install -m 644 "$icons/Assets.car" "$icons/AppIcon.icns" "$design/ClassicIcon.icns" "$app/Contents/Resources/"
(cd "$icons" && /usr/libexec/PlistBuddy -c 'Merge IconInfo.plist' "$plist")
plutil -lint "$plist"
install -m 755 scripts/Connect.command "$app/Contents/Resources/Connect.command"
if [[ -x target/cloud/rclone ]]; then
    mkdir -p "$app/Contents/Helpers"
    install -m 755 target/cloud/rclone "$app/Contents/Helpers/rclone"
    install -m 644 target/cloud/rclone-README.txt "$app/Contents/Resources/"
    codesign --force --sign - --timestamp=none "$app/Contents/Helpers/rclone"
fi
reminder="$app/Contents/Library/LoginItems/TidyBay Trash Reminder.app"
mkdir -p "$reminder/Contents/MacOS"
xcrun swiftc -O -whole-module-optimization -parse-as-library -swift-version 5 \
    -target "$(uname -m)-apple-macosx$MACOSX_DEPLOYMENT_TARGET" \
    macos/Uninstall/TrashMonitor.swift macos/TrashReminder/Agent.swift \
    -o "$reminder/Contents/MacOS/TrashReminder"
helper_plist="$reminder/Contents/Info.plist"
cp macos/TrashReminder/Info.plist "$helper_plist"
for key in CFBundleVersion CFBundleShortVersionString; do
    plutil -insert "$key" -string "$(plutil -extract "$key" raw -o - "$plist")" "$helper_plist"
done
plutil -lint "$helper_plist"
codesign --force --sign - --timestamp=none "$reminder"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
if [[ -d "dist/$name.app" ]]; then mv "dist/$name.app" "$build/previous.app"; fi
mv "$app" dist/
app="$PWD/dist/$name.app"
printf '%s\n' "$app"
if [[ "${1:-}" == run ]]; then
    shift
    open -n "$app" --args "$@"
fi
