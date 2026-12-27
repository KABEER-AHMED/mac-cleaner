<img src="docs/icon.png" width="96" alt="Mac Cleaner icon">

# Mac Cleaner

A small native Mac app that shows where your storage went and helps you clear out what you don't
need. It doesn't use the internet, needs no account, and does nothing in the background: when
it's closed, it isn't running.

![Overview: one bar for the whole disk, with sample data](docs/overview.png)

Every gigabyte has a place in the picture, including space macOS won't let apps look into.
Nothing is removed until you have seen the full list and confirmed it.

A read-only plugin for Claude is on the [`mcp-plugin`](https://github.com/KABEER-AHMED/mac-cleaner/tree/mcp-plugin) branch.

| Explorer | Confirming |
|---|---|
| ![Map of the disk, with sample data](docs/explorer.png) | ![The list shown before anything is removed, with sample data](docs/confirm.png) |

> **Before you use it:** this was made for one Mac (Apple silicon, macOS 27) and has only been tested there.
> It can delete things for good. Read the list before you confirm, and keep a backup.

**You need** macOS 26 or later and Xcode with Swift 6.2 or later.

## Install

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

To uninstall, quit the app and move it to the Trash. Its history is in
`~/Library/Application Support/Mac Cleaner`.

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
