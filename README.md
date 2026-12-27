<img src="docs/icon.png" width="96" alt="Mac Cleaner icon">

# Mac Cleaner

A small native Mac app that shows where your storage went and helps you clear out what you don't
need. It doesn't use the internet, needs no account, and does nothing in the background: when
it's closed, it isn't running.

![Overview: one bar for the whole disk, with sample data](docs/overview.png)

Every gigabyte has a place in the picture, including space macOS won't let apps look into.
Nothing is removed until you have seen the full list and confirmed it.

It also comes as a **[read-only plugin for Claude](#use-it-from-claude)**, so you can ask about storage from any project.

| Explorer | Confirming |
|---|---|
| ![Map of the disk, with sample data](docs/explorer.png) | ![The list shown before anything is removed, with sample data](docs/confirm.png) |

> **Before you use it:** this was made for one Mac (Apple silicon, macOS 27) and has only been tested there.
> It can delete things for good. Read the list before you confirm, and keep a backup.

**You need** macOS 26 or later and Xcode with Swift 6.2 or later.

## Install the app

1. **Make the signing certificate** (once, 2 minutes, [steps below](#1-signing-certificate)).
   You can skip this, but then macOS may forget your Full Disk Access permission after each rebuild.
2. **Build and install:**
   ```sh
   git clone https://github.com/KABEER-AHMED/mac-cleaner.git
   cd mac-cleaner
   scripts/install.sh
   ```
3. Open **Mac Cleaner** from Applications or Spotlight.
4. **Turn on Full Disk Access** (once, [steps below](#2-full-disk-access)), then scan.

## Two things only you can do

### 1. Signing certificate

**Why:** macOS remembers permissions by an app's signature. Without a certificate, every rebuild
looks like a brand new app. With one, your permission carries over. The certificate is only
used on this Mac.

1. Press ⌘Space, type **Keychain Access** and open it. If macOS offers the Passwords app instead,
   choose to open Keychain Access.
2. In the menu bar: **Keychain Access → Certificate Assistant → Create a Certificate…**
3. Fill in:
   - Name: `Mac Cleaner Local Signing` (exactly this)
   - Identity Type: **Self Signed Root**
   - Certificate Type: **Code Signing**
4. Optional: tick **Let me override defaults** and set the validity to 3650 days. Otherwise it lasts
   one year. Leave everything else as it is.
5. Click **Create**, then **Done**.
6. Run `scripts/install.sh`. If macOS asks whether `codesign` may use the key, enter your Mac
   password and click **Always Allow**.

### 2. Full Disk Access

**Why:** macOS hides some folders from every app until you allow it, including the data of many
apps and games. Without it, that space shows up as "not readable".

1. Install the app first, and quit it if it's open.
2. Open **System Settings → Privacy & Security → Full Disk Access**.
3. If Mac Cleaner is in the list, turn it on. If not, click **+**, choose
   **Applications → Mac Cleaner**, and make sure its switch is on.
4. Open Mac Cleaner and scan again.

## Everyday use

1. **Overview** shows what fills the disk. Anything macOS won't let the app read gets its own row.
2. **Explorer** is a map of the whole disk. Click into the big blocks.
3. **Clean Up**, **AI Models**, **Apps**, **Developer** and **Large & Duplicate Files** list things
   you can remove. Tick what you want gone.
4. Check the list and confirm. Nothing is removed before that.
5. For anything that went to the Trash, **empty the Trash** to get the space back.
6. **History** lists everything that was removed.

| Label | Meaning |
|---|---|
| Safe | Rebuilds itself when needed |
| Your call | Yours to decide. Read the note first |
| Info | Shown so you know. The app doesn't remove it |

Sizes are what you'd really get back, which can be less than the file size. macOS lets copies of a
file share the same space, so deleting one copy may free almost nothing.

## Use it from Claude

The same scanner is also a plugin for [Claude Code](https://code.claude.com), so you can ask about storage
from any project: what fills this folder, what grew since yesterday, what could go.

**It can only look.** The plugin has no tool that deletes, moves or changes anything. To remove something, use
the app, which lists every path and asks first.

### Set it up

1. Get the code and build the server (about a minute):
   ```sh
   git clone https://github.com/KABEER-AHMED/mac-cleaner.git
   cd mac-cleaner
   git switch mcp-plugin        # until this branch is merged into main
   scripts/install-mcp.sh
   ```
2. In Claude Code, add the plugin from that folder. It then works in all your projects:
   ```
   /plugin marketplace add /full/path/to/mac-cleaner
   /plugin install mac-cleaner@mac-cleaner
   ```
3. Start a new session.

Keep the `mac-cleaner` folder: Claude reads the plugin from it. If you move it, remove the marketplace and add it again.

To update, run `git pull` and `scripts/install-mcp.sh`, then restart Claude.

### Commands

| Command | What you get |
|---|---|
| `/mac-cleaner:space [folder]` | How full the Mac is, and what fills it |
| `/mac-cleaner:project [folder]` | This project: total, what can be rebuilt, Git history, biggest files |
| `/mac-cleaner:new-files [hours] [folder]` | Where new data is going |
| `/mac-cleaner:access [paths]` | Which folders can be read and written, and why not |
| `/mac-cleaner:cleanup [safe, review or info]` | What could be cleaned, and how much would come back |

Or just ask: *"Why is my disk full?"*, *"What in this project takes up so much space?"*

### Tools

| Tool | Answers | Takes about |
|---|---|---|
| `disk_space` | Total, used, free, swap, Time Machine snapshots | instant |
| `folder_sizes` | Size tree of any folder, or `/` for the whole disk | 1 s for a project, 30 s for the disk |
| `project_report` | One overview of a project | 1 s |
| `large_files` | Biggest single files | as above |
| `recent_files` | Files of 1 MB or more changed in the last hours, with totals per folder | as above |
| `cleanup_suggestions` | Caches, old versions, simulators, AI models, build folders | disk scan plus 10 s |
| `app_storage` | Each app with its hidden data, and leftovers of removed apps | disk scan plus 1 s |
| `check_access` | Readable, writable, or blocked and why | instant |

A whole-disk scan is reused for 10 minutes. Ask for a refresh to scan again.

### What Claude sees

- The server runs on your Mac and makes no network connections. Its answers go to Claude like anything else in your
  conversation, and they hold **names of files, folders and apps, with sizes and dates**. File contents are never included.
  If a folder's names are private, don't ask about that folder. For browsers, Claude gets the total size of website
  data, not the names of the sites.
- It sees what the app running Claude may see. macOS may ask you to allow folders such as Desktop or Documents.
  Full Disk Access for that app shows more, but it also gives everything else in that app the same access, so leave
  it off unless you need it.
- To list suggestions it asks installed tools what they would clean (for example `brew cleanup --dry-run`). None of
  these questions change anything.

### Other apps that speak MCP

`scripts/install-mcp.sh` puts a normal MCP server (standard input and output) here. Point any client at it:

```json
{
  "mcpServers": {
    "mac-cleaner": {
      "command": "/Users/YOU/Library/Application Support/Mac Cleaner/bin/mac-cleaner-mcp"
    }
  }
}
```

## How deleting stays safe

- Nothing runs by itself, and nothing goes without a list and your confirmation.
- Your files, apps and AI models from LM Studio go to the **Trash**, so you can put them back.
- Only caches and leftovers on a fixed list are deleted for good. The app labels them.
- Simulators, Docker, Ollama, conda and Homebrew are cleaned with their own commands. That is **permanent**.
  Docker volumes are never touched.
- macOS files, passwords, photo libraries, Mail, Messages, iCloud files and your Zen profile are off limits.
- If an app is open, its data can't be cleaned until you quit it.
- Every path is checked when the list is made and again right before removal. If something was
  swapped or changed in between, it stays. Links are never followed.
- Each removal is written to the history first. If that fails, nothing is removed.

## Rebuild after a change

Quit Mac Cleaner and run `scripts/install.sh`. It checks the new build and moves the old copy to
the Trash.

- **Asked for Full Disk Access again?** The app was built without the certificate, or with a new one.
  In the Full Disk Access list, select Mac Cleaner, click **−**, then add it back with **+**.
- **Certificate expired?** Delete it in Keychain Access, make a new one with the same name, rebuild,
  and add the app to Full Disk Access again.

To uninstall, quit the app and move it to the Trash. Its history, and the server for Claude, are in
`~/Library/Application Support/Mac Cleaner`. To remove the plugin from Claude: `/plugin uninstall mac-cleaner@mac-cleaner`,
then `/plugin marketplace remove mac-cleaner`.

## Known limits

- Files owned by macOS, such as update leftovers, are shown but not removed.
- Swap and snapshots belong to macOS. They are shown, not cleaned.
- Zen's website data is shown only. Clear it in Zen's own settings.
- For some things, like Docker images, the space you'll get back can't be known in advance.
- Homebrew is recognised in `/opt/homebrew` and Anaconda in `/opt/anaconda3`. Other places are only measured.
- Without Full Disk Access, the results are incomplete.

## Development

Swift 6 and SwiftUI, no outside packages. Needs Xcode.

| Folder in `Sources/` | What it does |
|---|---|
| `CleanerCore` | Shared types, the safety rules (`SafetyPolicy`), and `Remover`, the only code that can delete |
| `ScanKit` | Reads the disk and adds up sizes |
| `RulesKit` | Known places worth cleaning, each with an explanation |
| `InventoryKit` | Apps, leftovers from removed apps, large files, duplicates |
| `UICore` | App state and shared parts of the interface, plus made-up data for previews |
| `UIMain`, `UILists` | The screens |
| `MacCleaner` | The app itself, connecting all of the above |
| `MCPKit`, `mac-cleaner-mcp` | The read-only server for Claude. The plugin itself is in `plugin/` |
| `mcprobe` | Command line check of the scanner. It can't delete anything |
| `snapmain`, `snaplists` | Draw the screens to PNG files using made-up data |

```sh
swift test                              # all tests; they only delete in throwaway folders
swift run -c release mcprobe volume     # what macOS says about the disk
swift run -c release mcprobe scan       # scan and print the biggest folders
swift run snapmain /tmp/mac-cleaner     # pictures of the main screens
swift run snaplists /tmp/mac-cleaner    # pictures of the list screens
swift scripts/make-icon.swift           # redraw the icon into Resources/
scripts/build-app.sh                    # build only, into build/Mac Cleaner.app
```

`mcprobe` run from a terminal uses the terminal's permissions, so its totals can differ from the app's.

Script settings, mostly for testing: `MC_SCRATCH` (where Swift keeps build files), `MC_APPS_DIR`
(install somewhere else) and `MC_TRASH_DIR` (a pretend Trash).
