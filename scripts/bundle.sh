#!/bin/bash
# MIT License - Copyright (c) fintonlabs.com
# Builds build/Strata.app and signs it. Does not notarise, install or publish.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$(cat VERSION)"; APP="build/Strata.app"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/Strata"
[ -d "$APP" ] && command rm -r "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
command cp -f "$BIN" "$APP/Contents/MacOS/Strata"
strip -x "$APP/Contents/MacOS/Strata"
command cp -f Resources/Strata.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Strata</string>
<key>CFBundleDisplayName</key><string>Strata</string>
<key>CFBundleIdentifier</key><string>com.fintonlabs.strata</string>
<key>CFBundleExecutable</key><string>Strata</string>
<key>CFBundleIconFile</key><string>Strata</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>StrataUpdateRepo</key><string>justynroberts/strata</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>MIT License - Copyright (c) fintonlabs.com</string>
<key>CFBundleDocumentTypes</key><array><dict>
  <key>CFBundleTypeName</key><string>Folder</string><key>CFBundleTypeRole</key><string>Viewer</string>
  <key>LSHandlerRank</key><string>Alternate</string>
  <key>LSItemContentTypes</key><array><string>public.folder</string><string>public.volume</string></array>
</dict></array>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>NSLocalNetworkUsageDescription</key><string>Strata connects to file servers and to an Ollama server if you set one up.</string>
<key>NSDesktopFolderUsageDescription</key><string>Strata shows and manages the files on your Desktop.</string>
<key>NSDocumentsFolderUsageDescription</key><string>Strata shows and manages the files in Documents.</string>
<key>NSDownloadsFolderUsageDescription</key><string>Strata shows and manages the files in Downloads.</string>
<key>NSRemovableVolumesUsageDescription</key><string>Strata shows and manages the files on your external disks.</string>
<key>NSNetworkVolumesUsageDescription</key><string>Strata shows and manages the files on your network disks.</string>
</dict></plist>
P
# A stable signature is what keeps macOS folder permissions from being asked for again after each build.
ID="$(security find-identity -v -p codesigning 2>/dev/null | grep 'Developer ID Application' | head -1 | sed -E 's/.*"(.*)"/\1/' || true)"
if [ -n "$ID" ]; then codesign --force --options runtime --timestamp --sign "$ID" "$APP"; else echo "No Developer ID, signing for this Mac only."; codesign --force --sign - "$APP"; fi
codesign --verify --strict "$APP"
# Anything that only exists on the machine that built it must not be inside.
if strings -a "$APP/Contents/MacOS/Strata" | grep -E "/Users/|\.build/|STRATA_SCRIPT"; then echo "The app contains a path from this Mac or the test driver." >&2; exit 1; fi
echo "Built $APP ($VERSION)"
