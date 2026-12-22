#!/bin/zsh
# Builds "Claude Dashboard.app" into dist/. Usage: scripts/build_app.sh
set -euo pipefail
cd "${0:A:h}/.."
ROOT=$PWD
OUT="$ROOT/dist/Claude Dashboard.app"
TMP=$(mktemp -d)
# Assemble and sign outside ~/Desktop: files there pick up attributes codesign refuses.
APP="$TMP/Claude Dashboard.app"
trap 'rm -rf "$TMP"' EXIT

swift build -c release --product ClaudeDashboard
BIN=$(swift build -c release --show-bin-path)/ClaudeDashboard

# Icon
swiftc -O scripts/make_icon.swift -o "$TMP/make_icon"
"$TMP/make_icon" "$TMP/icon.png"
mkdir -p "$TMP/AppIcon.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$TMP/AppIcon.iconset" -o "$TMP/AppIcon.icns"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ClaudeDashboard"
cp "$TMP/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Claude Dashboard</string>
  <key>CFBundleDisplayName</key><string>Claude Dashboard</string>
  <key>CFBundleIdentifier</key><string>io.github.claude-dashboard</string>
  <key>CFBundleExecutable</key><string>ClaudeDashboard</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
xattr -cr "$APP"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify "$APP"
rm -rf "$OUT"; mkdir -p "$ROOT/dist"
ditto --norsrc --noextattr "$APP" "$OUT"
codesign --verify "$OUT" 2>/dev/null || echo "note: the copy in dist/ picked up attributes; install from it with ditto --noextattr"
echo "Built: $OUT"
