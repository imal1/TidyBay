#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
export CARGO_TARGET_DIR="$PWD/target"
cargo build --locked -p desktop-bridge
xcrun swiftc -parse-as-library -swift-version 5 \
    -target "$(uname -m)-apple-macosx$MACOSX_DEPLOYMENT_TARGET" \
    -import-objc-header macos/Bridge.h macos/Platform/{Storage,Theme,Workspace,MenuBar}.swift macos/Disk/*.swift macos/Uninstall/*.swift macos/Maintenance/*.swift macos/Tools/*.swift \
    tests/NativeSmoke.swift tests/UninstallModelSmoke.swift tests/MaintenanceSmoke.swift tests/ToolsSmoke.swift -L target/debug -ldesktop_bridge -o target/native-smoke
target/native-smoke

fixture="$(mktemp -d "$PWD/target/maintenance-test.XXXXXXXX")"
trap 'rm -rf "$fixture"' EXIT
HOME="$fixture" TIDYBAY_TEST_HOME="$fixture" target/native-smoke --maintenance
mkdir "$fixture/tools"
HOME="$fixture/tools" TIDYBAY_TEST_HOME="$fixture/tools" target/native-smoke --tools
