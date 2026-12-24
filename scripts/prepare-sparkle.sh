#!/bin/bash
# Keep the signed SDK and signing tools out of the source tree.
set -euo pipefail
cd "$(dirname "$0")/.."
version=2.11.1
sha=d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
name="Sparkle-$version.tar.xz"
mkdir -p target/sparkle
archive="${SPARKLE_ARCHIVE:-$PWD/target/$name}"
if [[ ! -f "$archive" && -z "${SPARKLE_ARCHIVE:-}" ]]; then
    tmp="$(mktemp "$PWD/target/$name.XXXXXXXX")"
    trap '[[ ! -f "$tmp" ]] || unlink "$tmp"' EXIT
    curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 \
        "https://github.com/sparkle-project/Sparkle/releases/download/$version/$name" -o "$tmp"
    printf '%s  %s\n' "$sha" "$tmp" | shasum -a 256 -c -
    mv "$tmp" "$archive"
fi
printf '%s  %s\n' "$sha" "$archive" | shasum -a 256 -c -
tar -xf "$archive" -C target/sparkle ./Sparkle.framework ./bin ./LICENSE
codesign --verify --deep --strict target/sparkle/Sparkle.framework
