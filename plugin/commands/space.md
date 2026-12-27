---
description: "How full this Mac is, and what fills it"
argument-hint: "[folder, default: whole disk]"
allowed-tools: mcp__plugin_mac-cleaner_storage__disk_space, mcp__plugin_mac-cleaner_storage__folder_sizes
---

Call `disk_space`, then `folder_sizes` for this folder: $ARGUMENTS (if nothing is given, use `/` with depth 3).

Say in one line how much is free. Then show the biggest items in a small table, in plain words (for example "AI models from LM Studio", not only the path). Mention folders that could not be read. Do not delete anything.
