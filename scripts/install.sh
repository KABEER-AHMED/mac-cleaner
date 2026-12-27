#!/bin/bash
# Builds Mac Cleaner and puts it in /Applications. An older copy goes to the Trash.
# For testing only: MC_APPS_DIR (install somewhere else) and MC_TRASH_DIR (use a pretend Trash).
set -euo pipefail

readonly APP_NAME="Mac Cleaner"
readonly BUNDLE_ID="local.kabeerahmed.mac-cleaner"
readonly PRODUCT="MacCleaner"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
readonly ROOT
readonly APPS="${MC_APPS_DIR:-/Applications}"
readonly BUILT="$ROOT/build/$APP_NAME.app"
readonly TARGET="$APPS/$APP_NAME.app"

say() { printf '%s\n' "$*"; }
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

bundle_id() { /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null || true; }

check_not_running() {
    if pgrep -x -u "$(id -u)" "$PRODUCT" >/dev/null; then die "Mac Cleaner is open. Quit it, then run this again."; fi
}
check_target() {
    if [[ -L "$TARGET" ]]; then die "$TARGET is a link. Nothing was changed."; fi
    if [[ -e "$TARGET" && "$(bundle_id "$TARGET")" != "$BUNDLE_ID" ]]; then
        die "$TARGET is a different app. Nothing was changed."
    fi
}
to_trash() {
    if [[ -n "${MC_TRASH_DIR:-}" ]]; then mv "$1" "$MC_TRASH_DIR/$APP_NAME $(date +%H%M%S).$$.app"; else /usr/bin/trash "$1"; fi
}

[[ -d "$APPS" && -w "$APPS" ]] || die "Can't write to $APPS."
check_not_running
check_target
"$ROOT/scripts/build-app.sh"

# Copy fully first, then swap by renaming, so there is never a half-copied app in place.
stage="$(mktemp -d "$APPS/.mac-cleaner-install.XXXXXX")"
# Removes only the new copy. rmdir keeps the folder if an old copy is still in it.
cleanup() { rm -rf "$stage/new"; rmdir "$stage/old" "$stage" 2>/dev/null || true; }
trap cleanup EXIT
mkdir "$stage/new" "$stage/old"
new="$stage/new/$APP_NAME.app"
old="$stage/old/$APP_NAME.app"
ditto "$BUILT" "$new"
[[ "$(bundle_id "$new")" == "$BUNDLE_ID" ]] || die "The copy is not the app that was expected. Nothing was changed."
codesign --verify --strict --deep "$new" || die "The copy is damaged. Nothing was changed."

# Building takes a while, so look again.
check_not_running
check_target
if [[ -e "$TARGET" ]]; then mv "$TARGET" "$old" || die "Couldn't move the old copy. Nothing was changed."; fi
if ! mv "$new" "$TARGET"; then
    if [[ -e "$old" ]]; then mv "$old" "$TARGET"; fi
    die "Couldn't put the new copy in place. The old one is back."
fi
if [[ -e "$old" ]]; then
    if to_trash "$old"; then say "The old copy is in the Trash."; else say "Couldn't move the old copy to the Trash. It is in $stage/old"; fi
fi

# With two copies around, Spotlight would show both and Full Disk Access could go to the wrong one.
rm -rf "$BUILT"

say "Installed $TARGET"
say "Open it from Applications or Spotlight. The first time, turn on Full Disk Access (see README.md)."
