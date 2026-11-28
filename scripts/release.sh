#!/bin/bash
# Makes the files for a GitHub release in ./release:
#   Sidekick-<version>.dmg   drag-to-Applications disk image (what most people download)
#   Sidekick-<version>.zip   the same app, zipped
#   SHA256SUMS.txt           checksums to paste into the release notes
#
# Without an Apple Developer ID it signs ad-hoc, and people see the Gatekeeper warning once (see docs/INSTALL.md).
# With one, set both of these and the app is signed, notarized and stapled:
#   SIDEKICK_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
#   NOTARY_PROFILE=sidekick-notary   (created once with: xcrun notarytool store-credentials sidekick-notary …)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
OUT=release
NAME="Sidekick-$VERSION"

# Release builds must not use the developer's local self-signed certificate.
export SIDEKICK_SIGN_IDENTITY="${SIDEKICK_SIGN_IDENTITY:--}"
./scripts/build-app.sh

rm -rf "$OUT"
mkdir -p "$OUT/dmg"
ditto dist/Sidekick.app "$OUT/dmg/Sidekick.app"
ln -s /Applications "$OUT/dmg/Applications"

echo "▸ Making $NAME.dmg"
hdiutil create -volname "Sidekick" -srcfolder "$OUT/dmg" -ov -format UDZO "$OUT/$NAME.dmg" >/dev/null
if [ "$SIDEKICK_SIGN_IDENTITY" != "-" ]; then
  codesign --force --sign "$SIDEKICK_SIGN_IDENTITY" --timestamp "$OUT/$NAME.dmg"
fi

if [ -n "${NOTARY_PROFILE:-}" ]; then
  echo "▸ Notarizing (this takes a few minutes)"
  xcrun notarytool submit "$OUT/$NAME.dmg" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$OUT/$NAME.dmg"
  xcrun stapler staple "$OUT/dmg/Sidekick.app"
fi

echo "▸ Making $NAME.zip"
ditto -c -k --keepParent "$OUT/dmg/Sidekick.app" "$OUT/$NAME.zip"
rm -rf "$OUT/dmg"

( cd "$OUT" && shasum -a 256 "$NAME.dmg" "$NAME.zip" > SHA256SUMS.txt )
echo "✓ $OUT/$NAME.dmg"
echo "✓ $OUT/$NAME.zip"
cat "$OUT/SHA256SUMS.txt"
