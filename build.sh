#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="AntigravityLimits"
BUNDLE_ID="${BUNDLE_ID:-com.anrilombard.AntigravityLimits}"
DEST_APP="${1:-/Applications/${APP_NAME}.app}"

cd "$ROOT"
swift test
swift build -c release --arch arm64

BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
BIN="${BIN_DIR}/${APP_NAME}"
STAGE="${ROOT}/.build/${APP_NAME}.app"
rm -rf "$STAGE"
mkdir -p "${STAGE}/Contents/MacOS" "${STAGE}/Contents/Resources"

cp "$BIN" "${STAGE}/Contents/MacOS/${APP_NAME}"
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
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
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

rm -rf "$DEST_APP"
ditto "$STAGE" "$DEST_APP"
echo "Installed $DEST_APP ($(du -sh "$DEST_APP" | awk '{print $1}'))"
