#!/usr/bin/env bash
# Build BCCST and package it as a .app bundle (LSUIElement menu bar app).
# Usage:
#   ./Scripts/build.sh              # build + package -> dist/BCCST.app
#   ./Scripts/build.sh install      # build + package + copy to /Applications
#   ./Scripts/build.sh run          # build + package + launch immediately

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="BCCST"
DIST="$ROOT/dist"
APP_BUNDLE="$DIST/$APP_NAME.app"

echo "==> swift build -c release"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/$APP_NAME"
if [[ ! -x "$BIN_PATH" ]]; then
    echo "Build produced no binary at $BIN_PATH" >&2
    exit 1
fi

echo "==> packaging $APP_BUNDLE"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# Seed config: prefer a local config.json (gitignored, your real settings), fall back
# to the sanitized config.example.json that ships in the repo.
if [[ -f "$ROOT/config.json" ]]; then
    SEED_CONFIG="$ROOT/config.json"
else
    SEED_CONFIG="$ROOT/config.example.json"
fi
cp "$SEED_CONFIG" "$APP_BUNDLE/Contents/Resources/config.json"
echo "    seed: $SEED_CONFIG"

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>             <string>BCCST</string>
    <key>CFBundleDisplayName</key>      <string>Bois Club Custom Services Tracker</string>
    <key>CFBundleIdentifier</key>       <string>com.boisclub.bccst</string>
    <key>CFBundleVersion</key>          <string>0.1.0</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundlePackageType</key>      <string>APPL</string>
    <key>CFBundleExecutable</key>       <string>BCCST</string>
    <key>LSMinimumSystemVersion</key>   <string>13.0</string>
    <key>LSUIElement</key>              <true/>
    <key>NSHighResolutionCapable</key>  <true/>
    <key>NSSupportsAutomaticTermination</key><false/>
    <key>NSSupportsSuddenTermination</key>   <false/>
</dict>
</plist>
PLIST

echo "==> codesign (ad-hoc) so launchd is happy"
codesign --force --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo ""
echo "Built: $APP_BUNDLE"

case "${1:-}" in
    install)
        echo "==> installing to /Applications"
        rm -rf "/Applications/$APP_NAME.app"
        cp -R "$APP_BUNDLE" "/Applications/$APP_NAME.app"
        echo "Installed: /Applications/$APP_NAME.app"
        echo "Launch:  open -a $APP_NAME"
        ;;
    run)
        echo "==> launching"
        # Kill any prior instance to pick up the new build.
        pkill -x "$APP_NAME" 2>/dev/null || true
        sleep 0.3
        open "$APP_BUNDLE"
        ;;
esac
