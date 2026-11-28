# Installing Sidekick

## The quick way

1. Download `Sidekick-<version>.dmg` from the [latest release](https://github.com/alikhankanani-del/sidekick/releases/latest).
2. Open it and drag **Sidekick** onto **Applications**.
3. Open Sidekick from Applications and follow its setup checklist.

## "Apple could not verify Sidekick is free of malware"

That message appears because this build isn't **notarized** (Apple's paid check of who built an app). It does not
mean anything was found in it. You only need to get past it once:

**macOS 15 Sequoia and later**
1. Double-click Sidekick, then click **Done** on the warning.
2. Open **System Settings → Privacy & Security**.
3. Scroll to the bottom. Next to "Sidekick was blocked…", click **Open Anyway**, then confirm with your password.

**macOS 14 Sonoma**
- Right-click (or Control-click) Sidekick in Applications, choose **Open**, then **Open** again.

**Any version, from Terminal**
```bash
xattr -dr com.apple.quarantine /Applications/Sidekick.app
```

Prefer not to trust a download? Build it from source in one command, see the README.

## Check the download (optional)

Each release lists SHA-256 checksums. Compare with:
```bash
shasum -a 256 ~/Downloads/Sidekick-*.dmg
```

## Permissions keep switching off

Unsigned and ad-hoc signed apps get a new identity with every update, so macOS may forget a permission after you
update. Open **System Settings → Privacy & Security**, select the list (Accessibility, Screen Recording…), remove
Sidekick with **−**, add `/Applications/Sidekick.app` with **+**, and reopen Sidekick. This goes away once releases
are signed with a Developer ID.

## Uninstall

1. Quit Sidekick from its menu bar icon.
2. Drag `/Applications/Sidekick.app` to the Bin.
3. Optional, to remove chats and memory: delete `~/Library/Application Support/Sidekick`.
4. Optional: in Keychain Access, search for `local.sidekick.companion` and delete the saved keys.
