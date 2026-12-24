#!/bin/bash
# Optional, local to the project. No Homebrew installation or global configuration.
set -euo pipefail
cd "$(dirname "$0")/.."
case "$(uname -m)" in
  arm64) arch=arm64 ;;
  x86_64) arch=amd64 ;;
  *) echo "不支持的处理器" >&2; exit 1 ;;
esac
version=v1.76.1
base="rclone-$version-osx-$arch"
url="https://downloads.rclone.org/$version"
mkdir -p target/cloud
work="$(mktemp -d "$PWD/target/cloud/download.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
(
  cd "$work"
  if [[ -n "${RCLONE_ARCHIVE:-}" ]]; then
    cp "$RCLONE_ARCHIVE" "$base.zip"
  else
    curl -fsSL --retry 2 "$url/$base.zip" -o "$base.zip"
  fi
  curl -fsSL --retry 2 "$url/SHA256SUMS" -o SHA256SUMS
  grep "  $base.zip\$" SHA256SUMS | shasum -a 256 -c -
  unzip -q "$base.zip" "$base/rclone" "$base/README.txt"
  install -m 755 "$base/rclone" ../rclone
  install -m 644 "$base/README.txt" ../rclone-README.txt
)
