#!/bin/bash
# Builds the read-only MCP server and puts it where the Claude plugin looks for it.
# For testing: MC_MCP_DIR (install somewhere else), MC_SCRATCH (where Swift keeps build files).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
DIR="${MC_MCP_DIR:-$HOME/Library/Application Support/Mac Cleaner/bin}"
SCRATCH="${MC_SCRATCH:-$ROOT/.build}"
NAME="mac-cleaner-mcp"

command -v swift >/dev/null || { echo "Error: Swift is missing. Install Xcode first." >&2; exit 1; }
swift build --package-path "$ROOT" --scratch-path "$SCRATCH" -c release --product "$NAME"
built="$(swift build --package-path "$ROOT" --scratch-path "$SCRATCH" -c release --show-bin-path)/$NAME"

mkdir -p "$DIR"
new="$(mktemp "$DIR/.$NAME.XXXXXX")"
trap 'rm -f "$new"' EXIT
cp "$built" "$new"
chmod 755 "$new"
"$new" --version
# Renaming is safe even while an older copy is running.
mv -f "$new" "$DIR/$NAME"
echo "Installed $DIR/$NAME"
echo "Restart Claude if the plugin was already in use."
