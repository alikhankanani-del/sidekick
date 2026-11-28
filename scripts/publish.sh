#!/bin/bash
# One-time publish: creates the public GitHub repo, pushes the code and puts up the first release.
#   ./scripts/publish.sh
# Safe to run again: steps that are already done are skipped.
set -euo pipefail
cd "$(dirname "$0")/.."

REPO=alikhankanani-del/sidekick
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)

# 1. GitHub's official command line tool (installed into ~/.local/bin, no password needed).
GH=$(command -v gh || echo "$HOME/.local/bin/gh")
if [ ! -x "$GH" ]; then
  echo "▸ Installing GitHub's command line tool"
  V=$(curl -s https://api.github.com/repos/cli/cli/releases/latest | sed -n 's/.*"tag_name": "v\([^"]*\)".*/\1/p')
  TMP=$(mktemp -d)
  curl -sL -o "$TMP/gh.zip" "https://github.com/cli/cli/releases/download/v$V/gh_${V}_macOS_arm64.zip"
  curl -sL -o "$TMP/sums.txt" "https://github.com/cli/cli/releases/download/v$V/gh_${V}_checksums.txt"
  [ "$(shasum -a 256 "$TMP/gh.zip" | cut -d' ' -f1)" = "$(grep macOS_arm64.zip "$TMP/sums.txt" | cut -d' ' -f1)" ] || { echo "✗ Download checksum mismatch, stopping."; exit 1; }
  unzip -oq "$TMP/gh.zip" -d "$TMP"
  mkdir -p "$HOME/.local/bin"
  cp "$TMP/gh_${V}_macOS_arm64/bin/gh" "$HOME/.local/bin/gh"
  GH="$HOME/.local/bin/gh"
fi

# 2. Sign in (shows a one-time code; type it on the GitHub page that opens and click Authorize).
if ! "$GH" auth status -h github.com >/dev/null 2>&1; then
  echo "▸ Signing in to GitHub (choose the alikhankanani-del account)"
  "$GH" auth login -h github.com -p https -w
fi
"$GH" auth setup-git

# 3. Create the public repo and push.
if ! "$GH" repo view "$REPO" >/dev/null 2>&1; then
  echo "▸ Creating github.com/$REPO"
  "$GH" repo create "$REPO" --public --source . --remote origin --push \
    --description "An AI companion next to your Mac's cursor: ask out loud, it answers and points at things."
else
  git remote get-url origin >/dev/null 2>&1 || git remote add origin "https://github.com/$REPO.git"
  git push -u origin main
fi
"$GH" repo edit "$REPO" --enable-discussions --add-topic macos,swift,ai,assistant,accessibility,menubar-app,voice-assistant || true

# 4. Build and publish the first release.
if ! "$GH" release view "v$VERSION" -R "$REPO" >/dev/null 2>&1; then
  ./scripts/release.sh
  git tag -f "v$VERSION"
  git push origin "v$VERSION"
  cat > release/notes.md <<NOTES
**Sidekick $VERSION**, the first public release. An AI companion that lives next to your Mac's cursor.

### Install
1. Download **Sidekick-$VERSION.dmg** below, open it and drag Sidekick into Applications.
2. First open only (the app isn't notarized by Apple yet):
   - **macOS 15 or later:** open Sidekick, click **Done**, then System Settings → Privacy & Security → **Open Anyway**.
   - **macOS 14:** right-click Sidekick → **Open** → **Open**.
3. Follow the setup checklist. Hold **⌃⌥** and ask a question, or press **Option twice** to type.

Needs macOS 14+ on an Apple silicon Mac.

### Checksums (SHA-256)
\`\`\`
$(cat release/SHA256SUMS.txt)
\`\`\`
NOTES
  "$GH" release create "v$VERSION" "release/Sidekick-$VERSION.dmg" "release/Sidekick-$VERSION.zip" \
    -R "$REPO" --title "Sidekick $VERSION" --notes-file release/notes.md
fi

echo "✓ Live: https://github.com/$REPO"
open "https://github.com/$REPO"
