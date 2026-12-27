#!/bin/bash
# Starts the server that scripts/install-mcp.sh built. Standard output belongs to the protocol, so messages go to standard error.
set -euo pipefail
server="${MAC_CLEANER_MCP:-$HOME/Library/Application Support/Mac Cleaner/bin/mac-cleaner-mcp}"
if [[ ! -x "$server" ]]; then
    printf 'Mac Cleaner: the server is not installed yet. In a copy of the repository, run scripts/install-mcp.sh, then restart Claude.\n' >&2
    exit 1
fi
exec "$server"
