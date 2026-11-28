# Security

Sidekick can see your screen, type and click, so security reports matter a lot here.

**Please don't open a public issue for a vulnerability.** Use GitHub's private
[Report a vulnerability](https://github.com/alikhankanani-del/sidekick/security/advisories/new) button, or email MAINTAINER_EMAIL.
You'll get a reply within a few days.

## How Sidekick handles sensitive things

- **API keys** are stored in the macOS Keychain, never in files or logs.
- **The screen** is captured only while you hold the talk key or send a message, and only sent to the model you chose.
- **Agents** always ask before sending, posting, buying, deleting, signing in, typing passwords, changing settings,
  changing files or running commands (see `Sources/SidekickCore/Safety` and `ActionGuard.swift`).
- **⌘Esc** stops everything at once.
