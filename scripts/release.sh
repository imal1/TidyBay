#!/bin/bash
# Build for the stable GitHub channel. Publication is a separate, explicit step.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -m)" == arm64 && "$(cat app-name)" == TidyBay ]] || {
    echo "此发布渠道仅用于 Apple 芯片版 TidyBay。" >&2
    exit 1
}
account=io.github.imal1.TidyBay.updates
repo=https://github.com/imal1/TidyBay
plist=macos/Info.plist
version="$(plutil -extract CFBundleShortVersionString raw -o - "$plist")"
build="$(plutil -extract CFBundleVersion raw -o - "$plist")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ ]]
[[ "$(plutil -extract SUFeedURL raw -o - "$plist")" == "$repo/releases/latest/download/appcast.xml" ]]
notes="release-notes/$version.md"
[[ -s "$notes" ]] || { echo "缺少 $notes" >&2; exit 1; }

if [[ ! -x target/cloud/rclone ]]; then ./scripts/prepare-cloud.sh; fi
export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/cargo"$'\x1f'"--remap-path-prefix=$PWD=."
./scripts/build.sh
bin="$PWD/target/sparkle/bin"
[[ "$("$bin/generate_keys" --account "$account" -p)" == "$(plutil -extract SUPublicEDKey raw -o - "$plist")" ]] || {
    echo "发布密钥与应用内置公钥不匹配，已停止。" >&2
    exit 1
}
./scripts/sign-local.sh
app=dist/TidyBay.app
if LC_ALL=C grep -aFq -e "$HOME/" -e "$PWD/" "$app/Contents/MacOS/TidyBay"; then
    echo "程序仍包含构建机器的本地路径。" >&2
    exit 1
fi

mkdir -p dist/release
work="$(mktemp -d "$PWD/dist/release/stage.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
out="$work/v$version"
mkdir "$out"
base="TidyBay-$version-arm64"
prefix="$repo/releases/download/v$version/"
ditto -ck --keepParent "$app" "$out/$base.zip"
cp "$notes" "$out/$base.md"
"$bin/generate_appcast" --account "$account" --download-url-prefix "$prefix" \
    --maximum-deltas 0 --embed-release-notes "$out"
(
    cd "$out"
    xml_value() { xmllint --nonet --xpath "string($1)" appcast.xml; }
    [[ "$(xml_value '/rss/channel/*[local-name()="bundleIdentifier"]')" == "$(plutil -extract CFBundleIdentifier raw -o - "$OLDPWD/$plist")" ]]
    [[ "$(xml_value '//item/*[local-name()="version"]')" == "$build" ]]
    [[ "$(xml_value '//item/*[local-name()="shortVersionString"]')" == "$version" ]]
    [[ "$(xml_value '//item/*[local-name()="hardwareRequirements"]')" == arm64 ]]
    [[ "$(xml_value '//enclosure/@url')" == "$prefix$base.zip" ]]
    [[ "$(xml_value '//enclosure/@length')" == "$(stat -f %z "$base.zip")" ]]
    signature="$(xml_value '//enclosure/@*[local-name()="edSignature"]')"
    "$bin/sign_update" --account "$account" --verify appcast.xml
    "$bin/sign_update" --account "$account" --verify "$base.zip" "$signature"
    unlink "$base.md"
    shasum -a 256 "$base.zip" appcast.xml >SHA256SUMS
    shasum -a 256 -c SHA256SUMS
)
if [[ -d dist/release/v$version ]]; then mv "dist/release/v$version" "$work/previous"; fi
mv "$out" dist/release/
echo "dist/release/v$version"
