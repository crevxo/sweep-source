#!/bin/bash
# Builds Sweep.app into ./dist
set -e
cd "$(dirname "$0")"

APP="dist/Sweep.app"
echo "==> compiling"
swift build -c release

echo "==> assembling bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Sweep "$APP/Contents/MacOS/Sweep"

echo "==> privileged worker"
cp Resources/sweep-privileged.sh "$APP/Contents/Resources/sweep-privileged.sh"
cp Resources/cask-leftovers.json "$APP/Contents/Resources/cask-leftovers.json"
cp Resources/Sounds/*.ogg "$APP/Contents/Resources/"
cp Resources/Sounds/License.txt "$APP/Contents/Resources/Sounds-License.txt"
chmod +x "$APP/Contents/Resources/sweep-privileged.sh"

echo "==> icon"
rm -rf dist/Sweep.iconset
swift Tools/makeicon.swift dist/Sweep.iconset >/dev/null
iconutil -c icns dist/Sweep.iconset -o "$APP/Contents/Resources/Sweep.icns"
rm -rf dist/Sweep.iconset

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Sweep</string>
    <key>CFBundleDisplayName</key><string>Sweep</string>
    <key>CFBundleExecutable</key><string>Sweep</string>
    <key>CFBundleIdentifier</key><string>com.santiago.sweep</string>
    <key>CFBundleIconFile</key><string>Sweep</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.7.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
    <!-- Menu bar app: no Dock icon by default. The Dock icon is switched on at runtime
         only while the main window is open, then switched back off when it closes. -->
    <key>LSUIElement</key><true/>
    <!-- macOS suppresses a permission prompt entirely when its usage string is missing,
         which is why Automation silently failed before these were added. -->
    <key>NSAppleEventsUsageDescription</key>
    <string>Sweep uses System Events to list the apps that open automatically when you log in, so you can turn off the ones you do not want.</string>
    <key>NSDesktopFolderUsageDescription</key>
    <string>Sweep looks in your Desktop folder to find large and duplicate files. It never removes anything you have not ticked yourself.</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>Sweep looks in your Documents folder to find large and duplicate files. It never removes anything you have not ticked yourself.</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>Sweep looks in your Downloads folder to find old downloads, installers and unfinished files.</string>
    <key>NSSystemAdministrationUsageDescription</key>
    <string>Sweep needs Full Disk Access to measure and clean caches and leftovers across your Library folders.</string>
    <key>NSHumanReadableCopyright</key><string>Personal build</string>
</dict>
</plist>
PLIST

echo "==> signing"
# Signing with a stable local certificate rather than ad-hoc, so macOS keeps the app's
# Full Disk Access grant across rebuilds instead of dropping it every time.
IDENTITY="Sweep Local Signing"
if security find-identity -v -p codesigning | grep -q "$IDENTITY"; then
    codesign --force --deep --options runtime --sign "$IDENTITY" "$APP"
else
    echo "    (certificate missing — falling back to ad-hoc; FDA will need re-granting)"
    codesign --force --deep --sign - "$APP"
fi

echo "==> done: $APP"
