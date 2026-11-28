#!/bin/bash
# Builds a release Sidekick.app into ./dist. Needs only the Xcode Command Line Tools (xcode-select --install).
#
#   ./scripts/build-app.sh             build dist/Sidekick.app
#   ./scripts/build-app.sh --install   build, then copy it to /Applications
#
# If /Applications/Sidekick.app is a different app (another bundle id), it installs as
# "/Applications/Sidekick Companion.app" instead, so it never overwrites it.
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE_ID=local.sidekick.companion
APP=dist/Sidekick.app
echo "▸ Building release binary…"
swift build -c release --product Sidekick
BIN=$(swift build -c release --show-bin-path)

echo "▸ Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Fonts"
cp "$BIN/Sidekick" "$APP/Contents/MacOS/Sidekick"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/kokoro_server.py "$APP/Contents/Resources/kokoro_server.py"
cp Resources/Fonts/* "$APP/Contents/Resources/Fonts/"

ICON_DESIGN="${SIDEKICK_ICON:-shard}"
if [ ! -f .build/AppIcon.icns ] || [ scripts/make-icon.swift -nt .build/AppIcon.icns ] || [ "$(cat .build/AppIcon.design 2>/dev/null)" != "$ICON_DESIGN" ]; then
  echo "▸ Drawing icon ($ICON_DESIGN)"
  rm -rf .build/AppIcon.iconset
  swift scripts/make-icon.swift .build/AppIcon.iconset "$ICON_DESIGN"
  echo "$ICON_DESIGN" > .build/AppIcon.design
  iconutil -c icns .build/AppIcon.iconset -o .build/AppIcon.icns
fi
cp .build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# SIDEKICK_SIGN_IDENTITY picks a signing identity (e.g. "Developer ID Application: …").
# Otherwise a local self-signed "Sidekick Local Signing" identity is used when present (privacy permissions then
# survive rebuilds), else ad-hoc.
IDENTITY="${SIDEKICK_SIGN_IDENTITY:-Sidekick Local Signing}"
if [ "$IDENTITY" != "-" ] && security find-identity -p codesigning | grep -q "$IDENTITY"; then
  echo "▸ Signing with \"$IDENTITY\""
  SIGN="$IDENTITY"
  OPTS=(--options runtime --timestamp)
  [[ "$IDENTITY" == "Sidekick Local Signing" ]] && OPTS=()
else
  echo "▸ Signing (ad-hoc)"
  SIGN="-"
  OPTS=()
fi
codesign --force --sign "$SIGN" ${OPTS[@]+"${OPTS[@]}"} --identifier "$BUNDLE_ID" "$APP"
codesign --verify --verbose=1 "$APP"
echo "✓ Built $APP"

if [ "${1:-}" = "--install" ]; then
  DEST=/Applications/Sidekick.app
  if [ -d "$DEST" ]; then
    OTHER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$DEST/Contents/Info.plist" 2>/dev/null || true)
    [ "$OTHER" != "$BUNDLE_ID" ] && DEST="/Applications/Sidekick Companion.app"
  fi
  pkill -f "$DEST/Contents/MacOS/Sidekick" || true
  rm -rf "$DEST"
  ditto "$APP" "$DEST"
  echo "✓ Installed $DEST"
fi
