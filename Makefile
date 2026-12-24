.PHONY: build run test check release
build:
	./scripts/build.sh

release:
	./scripts/release.sh

run:
	./scripts/build.sh run

test:
	@if [ -x target/cloud/rclone ]; then \
		TEST_RCLONE="$(CURDIR)/target/cloud/rclone" cargo test --workspace --locked -- --include-ignored; \
	else cargo test --workspace --locked; fi
	./scripts/test-native.sh

check:
	./scripts/check-source.sh
	cargo fmt --all --check
	cargo clippy --workspace --locked --all-targets -- -D warnings
	./scripts/prepare-sparkle.sh
	xcrun swiftc -swift-version 5 -target "$$(uname -m)-apple-macosx14.0" -parse-as-library -F target/sparkle -import-objc-header macos/Bridge.h -typecheck macos/Platform/*.swift macos/Disk/*.swift macos/Uninstall/*.swift macos/Maintenance/*.swift macos/Tools/*.swift
	xcrun swiftc -swift-version 5 -target "$$(uname -m)-apple-macosx14.0" -parse-as-library -typecheck macos/Uninstall/TrashMonitor.swift macos/TrashReminder/Agent.swift

.PHONY: cloud
cloud:
	./scripts/prepare-cloud.sh
	./scripts/build.sh

.PHONY: test-trash
test-trash:
	cargo build --locked -p desktop-bridge
	xcrun swiftc -swift-version 5 -target "$$(uname -m)-apple-macosx14.0" -parse-as-library \
		-import-objc-header macos/Bridge.h macos/Disk/Bridge.swift macos/Uninstall/UninstallAPI.swift \
		tests/UninstallSmoke.swift -L target/debug -ldesktop_bridge -o target/uninstall-smoke
	target/uninstall-smoke
