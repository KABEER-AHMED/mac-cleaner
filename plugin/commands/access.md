---
description: "Which folders Claude can read and write here, and why not"
argument-hint: "[paths, default: the usual places]"
allowed-tools: mcp__plugin_mac-cleaner_storage__check_access
---

Call `check_access`. Paths, if any: $ARGUMENTS.

List what is readable and writable, then what is blocked and why. If Full Disk Access is off and matters here, explain that it is turned on for the app running Claude in System Settings, Privacy & Security, Full Disk Access, and that it is optional. Do not try to get around a block.
