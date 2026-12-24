#!/bin/bash
# Compare project-owned source only. Build artifacts and optional bundled tools live outside these paths.
set -euo pipefail
cd "$(dirname "$0")/.."
export LC_ALL=C
bytes() {
    find crates macos scripts tests -type f -name "$1" -exec cat {} + | wc -c | tr -d ' '
}
rust="$(bytes '*.rs')"
swift="$(bytes '*.swift')"
shell=$(( $(bytes '*.sh') + $(bytes '*.command') ))
headers="$(bytes '*.h')"
makefile="$(wc -c < Makefile | tr -d ' ')"
printf '{"Rust":%d,"Swift":%d,"Shell":%d,"C header":%d,"Makefile":%d}\n' "$rust" "$swift" "$shell" "$headers" "$makefile"
if ((rust <= swift || rust <= shell || rust <= headers || rust <= makefile)); then
    echo "Rust source must be the largest language share." >&2
    exit 1
fi
