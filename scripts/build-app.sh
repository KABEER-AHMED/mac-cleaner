#!/bin/bash
# Builds "build/Mac Cleaner.app". Changes nothing outside this project's build folders.
# MC_SCRATCH=/some/folder  puts Swift's build files there instead of .build
set -euo pipefail

readonly APP_NAME="Mac Cleaner"
readonly BUNDLE_ID="local.kabeerahmed.mac-cleaner"
readonly VERSION="1.0"
readonly PRODUCT="MacCleaner"
readonly SIGNING_NAME="Mac Cleaner Local Signing"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
readonly ROOT
readonly OUT="$ROOT/build"
readonly APP="$OUT/$APP_NAME.app"

say() { printf '%s\n' "$*"; }
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

[[ -f "$ROOT/Package.swift" ]] || die "Package.swift not found in $ROOT."
# A linked build folder could lead the clean-up below somewhere else.
[[ ! -L "$OUT" ]] || die "$OUT is a link. Remove the link and try again."
mkdir -p "$OUT"

say "Building (the first time takes a minute or two)..."
build=(swift build --package-path "$ROOT" --scratch-path "${MC_SCRATCH:-$ROOT/.build}" -c release --product "$PRODUCT")
"${build[@]}"
binary="$("${build[@]}" --show-bin-path)/$PRODUCT"
[[ -x "$binary" ]] || die "The build finished but $binary is missing."
if [[ ! -f "$ROOT/Resources/AppIcon.icns" ]]; then
    say "Drawing the icon..."
    swift "$ROOT/scripts/make-icon.swift" "$ROOT/Resources"
fi

# Assemble next to the old copy and swap at the end, so a failed build never leaves half an app.
stage="$(mktemp -d "$OUT/.stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
new="$stage/$APP_NAME.app"
mkdir -p "$new/Contents/MacOS" "$new/Contents/Resources"
install -m 755 "$binary" "$new/Contents/MacOS/$PRODUCT"
strip -rSTx "$new/Contents/MacOS/$PRODUCT" 2>/dev/null || die "strip failed."
install -m 644 "$ROOT/Resources/AppIcon.icns" "$new/Contents/Resources/AppIcon.icns"

cat > "$new/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key><string>$PRODUCT</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$(date +%Y%m%d.%H%M)</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticTermination</key><false/>
    <key>NSSupportsSuddenTermination</key><false/>
    <key>NSDesktopFolderUsageDescription</key><string>To show how much space your Desktop uses.</string>
    <key>NSDocumentsFolderUsageDescription</key><string>To show how much space your Documents use.</string>
    <key>NSDownloadsFolderUsageDescription</key><string>To find old installers and large files in Downloads.</string>
    <key>NSRemovableVolumesUsageDescription</key><string>To tell other disks apart from this Mac's own storage.</string>
</dict>
</plist>
PLIST
plutil -lint "$new/Contents/Info.plist" >/dev/null || die "Info.plist is not valid."

# No -v: a self-made certificate works for signing even if macOS doesn't list it as "valid".
identity="$(security find-identity -p codesigning 2>/dev/null | awk -v n="\"$SIGNING_NAME\"" 'index($0, n) { print $2; exit }')" || identity=""
# The hardened runtime stops other programs from loading code into an app that has Full Disk Access.
if [[ -n "$identity" ]]; then
    codesign --force --options runtime --timestamp=none --identifier "$BUNDLE_ID" --sign "$identity" "$new" ||
        die "Couldn't sign with \"$SIGNING_NAME\". If macOS asked for your password, choose Always Allow. If the certificate has expired, make a new one (see README.md)."
else
    codesign --force --options runtime --timestamp=none --identifier "$BUNDLE_ID" --sign - "$new" 2>/dev/null || die "Couldn't sign the app."
fi
codesign --verify --strict --deep "$new" || die "The signature check failed."

rm -rf "$APP"
mv "$new" "$APP"

say "Built $APP ($(du -sh "$APP" | awk '{ print $1 }'))"
if [[ -n "$identity" ]]; then
    say "Signed with \"$SIGNING_NAME\", so Full Disk Access carries over to new builds."
else
    say "Note: no \"$SIGNING_NAME\" certificate was found, so the app has only a temporary signature."
    say "      It works, but macOS may ask you to turn on Full Disk Access again after each rebuild."
    say "      README.md shows how to make the certificate once."
fi
