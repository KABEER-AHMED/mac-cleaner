# Mac Cleaner for Claude

Ask Claude about storage on your Mac, from any project: how much is free, what fills a folder, what changed lately, what could be
cleaned up, and which folders can be read. The plugin only looks. It has no tool that deletes, moves or changes anything.

It needs a small server that you build once on your own Mac: in a copy of the
[repository](https://github.com/KABEER-AHMED/mac-cleaner), run `scripts/install-mcp.sh` (needs macOS 26 and Xcode), then restart Claude.

Commands: `/mac-cleaner:space`, `/mac-cleaner:project`, `/mac-cleaner:new-files`, `/mac-cleaner:access`, `/mac-cleaner:cleanup`.

Answers hold names, sizes and dates of files, folders and apps, which become part of your conversation with Claude. File contents are
never included. See the repository's README for details.
