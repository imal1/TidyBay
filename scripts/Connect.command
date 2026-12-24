#!/bin/bash
set -eu
for tool in "$(dirname "$0")/../Helpers/rclone" /opt/homebrew/bin/rclone /usr/local/bin/rclone "$HOME/.local/bin/rclone"; do
    if [[ -x "$tool" ]]; then
        exec "$tool" config
    fi
done
echo "请先安装 rclone"
exit 1
