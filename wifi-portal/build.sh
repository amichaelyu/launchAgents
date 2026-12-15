#!/bin/bash
# Builds "Wi-Fi Portal.app": the engine (src/engine.swift) and accept.js in an
# app bundle with its own name, icon and ad-hoc signature, so its notifications
# say "Wi-Fi Portal" and clicking one opens the app.
#   wifi-portal/build.sh <outdir> [version]
set -euo pipefail

src=$(cd "$(dirname "$0")" && pwd)/src
mkdir -p "$1"
out=$(cd "$1" && pwd)
version=${2:-0.0.0-dev}
app="$out/Wi-Fi Portal.app"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

swiftc -O -swift-version 5 -suppress-warnings -framework WebKit -framework UserNotifications \
  "$src/engine.swift" -o "$tmp/wifi-portal-engine"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$tmp/wifi-portal-engine" "$app/Contents/MacOS/"
cp "$src/accept.js" "$app/Contents/Resources/"
cat >"$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.github.amichaelyu.wifi-portal</string>
  <key>CFBundleName</key><string>Wi-Fi Portal</string>
  <key>CFBundleDisplayName</key><string>Wi-Fi Portal</string>
  <key>CFBundleExecutable</key><string>wifi-portal-engine</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <!-- No Dock icon, except while the sign-in window is open. -->
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# The icon is drawn by the engine itself (SF Symbol "wifi"); skip it if that fails.
if "$tmp/wifi-portal-engine" make-icon "$tmp/icon.png"; then
  set=$tmp/AppIcon.iconset
  mkdir -p "$set"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$tmp/icon.png" --out "$set/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) "$tmp/icon.png" --out "$set/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$set" -o "$app/Contents/Resources/AppIcon.icns"
else
  echo "warning: could not draw the icon; building without one" >&2
fi

codesign --force --sign - "$app"
echo "built $app"
