# Contributing to Sidekick

Thanks for helping. Small, focused pull requests get reviewed fastest.

## Getting set up

```bash
xcode-select --install          # Apple's command line tools (full Xcode is not needed)
./scripts/build-app.sh --install
swift test
```

Open the app from /Applications yourself, not from Terminal, so macOS asks for permissions on behalf of Sidekick
and not your terminal.

**Tip:** privacy permissions are tied to the app's signature. To stop re-granting them after every build, create a
self-signed code-signing certificate named `Sidekick Local Signing` in Keychain Access
(Certificate Assistant → Create a Certificate → Code Signing). The build script uses it automatically.

## Before you open a pull request

- `swift build` and `swift test` pass.
- One change per pull request. Describe what you saw before, what you see now, and how you tested it.
- UI changes: add a screenshot or a short screen recording.
- No API keys, tokens or personal data anywhere in the diff. Keys belong in the Keychain.
- Keep the code style you see around you: small types, comments that say *why*, no new dependencies without a reason.

## Where things live

| Area | Files |
|---|---|
| The pointer next to the cursor | `Sources/Sidekick/CompanionOverlay.swift`, `CompanionController.swift` |
| Option-twice chat bar | `Sources/Sidekick/TopChat.swift` |
| Menu bar and settings window | `AppDelegate.swift`, `StudioKit.swift`, `StudioCompanion.swift`, `SettingsView.swift` |
| Reading the screen, pointing tags | `Sources/SidekickCore/Companion/` |
| Model clients | `Sources/SidekickCore/Cloud/`, `Sources/SidekickCore/Ollama/` |
| Agent safety rules | `Sources/SidekickCore/Safety/`, `Sources/SidekickCore/Agent/ActionGuard.swift` |

## Good first issues

Look for the `good first issue` label. Translations of the spoken prompts, new hold-key options and better
multi-monitor tests are all welcome.

## Code of conduct

Be kind. See [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
