# Releasing

## Every release

1. Bump `CFBundleShortVersionString` (and `CFBundleVersion`) in `Resources/Info.plist`, and add a section to `CHANGELOG.md`.
2. `swift test`
3. `./scripts/release.sh` → `release/Sidekick-<version>.dmg`, `.zip` and `SHA256SUMS.txt`
4. Open the DMG on a second Mac or a fresh user account and check it installs and opens.
5. Commit, tag and publish:
   ```bash
   git commit -am "Release <version>"
   git tag v<version>
   git push origin main --tags
   gh release create v<version> release/Sidekick-<version>.dmg release/Sidekick-<version>.zip \
     --title "Sidekick <version>" --notes-file release-notes.md
   ```
   Paste the checksums and the "first open" steps from docs/INSTALL.md into the notes.

## Signing and notarization (when you have an Apple Developer account)

Without this, people see the Gatekeeper warning once (docs/INSTALL.md explains how to get past it). With it, the app
opens with no warning and permissions survive updates.

1. Join the Apple Developer Program ($99/year) at developer.apple.com.
2. In Xcode → Settings → Accounts → Manage Certificates, create a **Developer ID Application** certificate.
   Check it: `security find-identity -p codesigning -v`
3. Make an app-specific password at account.apple.com, then store notary credentials once:
   ```bash
   xcrun notarytool store-credentials sidekick-notary \
     --apple-id "you@example.com" --team-id "TEAMID" --password "app-specific-password"
   ```
   (This saves them in your Keychain. Never put them in the repo.)
4. Release with both set:
   ```bash
   SIDEKICK_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
   NOTARY_PROFILE=sidekick-notary ./scripts/release.sh
   ```
5. Check: `spctl -a -vv -t install release/Sidekick-<version>.dmg` should say "accepted, source=Notarized Developer ID".

Also change the bundle id in `Resources/Info.plist` and `scripts/build-app.sh` from `local.sidekick.companion` to a
domain you own (for example `com.yourname.sidekick`) before the first signed release, because it can't change later
without people losing their settings.

## Later: automatic updates

[Sparkle](https://sparkle-project.org) is the standard for apps outside the App Store. It needs signed releases, so
add it after notarization works.
