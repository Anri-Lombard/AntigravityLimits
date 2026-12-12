#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Usage Depth"
BUNDLE_ID="${BUNDLE_ID:-com.anrilombard.UsageDepth}"
DEST_APP="${1:-/Applications/${APP_NAME}.app}"

cd "$ROOT"
swift test
swift build -c release --arch arm64

BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
BIN="${BIN_DIR}/AntigravityLimits"
STAGE="${ROOT}/.build/${APP_NAME}.app"
rm -rf "$STAGE"
mkdir -p "${STAGE}/Contents/MacOS" "${STAGE}/Contents/Resources"

cp "$BIN" "${STAGE}/Contents/MacOS/${APP_NAME}"
ICONSET="$ROOT/.build/Depth.iconset"
if "$BIN" --render-icon "$ICONSET"; then
  iconutil -c icns "$ICONSET" -o "$STAGE/Contents/Resources/Depth.icns"
fi
cp "$ROOT/CodexBar-LICENSE.txt" "${STAGE}/Contents/Resources/"
strip -x "${STAGE}/Contents/MacOS/${APP_NAME}" 2>/dev/null || true

cat > "${STAGE}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleIconFile</key>
    <string>Depth</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleDisplayName</key>
    <string>Usage Depth</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>3.2.0</string>
    <key>CFBundleVersion</key>
    <string>5</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

# Sign with local Apple Development identity if available, else ad-hoc.
SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/ {print $2; exit}')"
if [[ -n "$SIGN_ID" ]]; then
  codesign --force --deep --sign "$SIGN_ID" "$STAGE"
else
  codesign --force --deep --sign - "$STAGE"
fi
codesign --verify --deep --strict "$STAGE"

if [[ "$DEST_APP" != *.app || "$DEST_APP" == "$STAGE" ]]; then
  echo "Choose a destination ending in .app outside the staging directory." >&2
  exit 1
fi
if [[ -e "$DEST_APP" ]]; then
  existing_id="$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$DEST_APP/Contents/Info.plist")"
  [[ "$existing_id" == "$BUNDLE_ID" ]] || { echo "Different app at destination" >&2; exit 1; }
fi
mkdir -p "$(dirname "$DEST_APP")"
ditto "$STAGE" "$DEST_APP"
codesign --verify --deep --strict "$DEST_APP"
echo "Installed $DEST_APP ($(du -sh "$DEST_APP" | awk '{print $1}'))"
