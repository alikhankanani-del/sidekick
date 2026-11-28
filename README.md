<p align="center">
  <img src="docs/images/icon.png" width="96" alt="Sidekick icon">
</p>

<h1 align="center">Sidekick</h1>

<p align="center"><b>An AI companion that lives next to your cursor on the Mac.</b><br>
Hold a key, ask out loud, and it answers in a natural voice, points at the thing you're looking for, and can do the clicking for you.</p>

<p align="center">
  <a href="https://github.com/alikhankanani-del/sidekick/releases/latest"><b>⬇︎ Download for macOS</b></a> ·
  <a href="#install-in-2-minutes">Install</a> ·
  <a href="#how-to-use-it">How to use it</a> ·
  <a href="#privacy">Privacy</a>
</p>

<!-- TODO before publishing: record docs/images/demo.gif (see docs/RECORDING.md), then remove these comment markers:
<p align="center"><img src="docs/images/demo.gif" width="720" alt="Sidekick pointing at a setting after a spoken question"></p>
-->

| It points at things | It tells you when it's done |
|---|---|
| ![Sidekick pointing at a checkbox with a short answer](docs/images/companion-pointing.png) | ![Sidekick's done state](docs/images/companion-done.png) |

## What it does

- **Talk to your screen.** Hold **⌃⌥** (Control + Option) and ask "what does this error mean?" or "where do I turn on dark mode?". Sidekick looks at the screen you're on and answers out loud in a sentence or two.
- **It points.** When something on screen matters, a small pointer flies over and points at it, or circles it.
- **"This" means what you mean.** Selected text, whatever is under your mouse, or the area you circle with the mouse while talking.
- **Type instead.** Press **Option twice** and a chat bar drops from the top of the screen.
- **Writes where you are.** "Write a reply saying I'll be late" types the text at your cursor. It never presses Enter for you, and ⌘Z undoes it.
- **Does small jobs.** "Sidekick agent, find me…" runs a background task with a card that asks before anything risky (sending, buying, deleting, passwords).
- **Works with every screen.** Multiple monitors, Retina and non-Retina, and plugging a display in or out while it runs.
- **Runs free.** Use free API tiers (Gemini, Groq), a fully local model (Ollama), or the Claude / ChatGPT plan you already pay for.
- **⌘Esc stops everything.**

## Install in 2 minutes

1. **Download** `Sidekick.dmg` from the [latest release](https://github.com/alikhankanani-del/sidekick/releases/latest).
2. Open it and drag **Sidekick** into **Applications**.
3. **First open only:** Sidekick isn't notarized by Apple yet, so macOS warns you once.
   - **macOS 15 Sequoia or later:** double-click Sidekick, click **Done** on the warning, then open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to Sidekick.
   - **macOS 14 Sonoma:** right-click **Sidekick** in Applications → **Open** → **Open**.
   - Or, in Terminal: `xattr -dr com.apple.quarantine /Applications/Sidekick.app`
4. Follow the setup checklist Sidekick shows you (permissions and one free key, with live check marks).

Requires **macOS 14 Sonoma or later** on an Apple silicon Mac (M1 or newer).

<details>
<summary><b>Why the warning?</b></summary>

Apple charges $99/year to notarize apps. Until this project does that, macOS can't confirm who built the download, so it asks you first. The full source is here, and you can build it yourself in one command (below) if you'd rather not trust a download. More in [docs/INSTALL.md](docs/INSTALL.md).
</details>

## Pick a brain (one is enough)

| Brain | Cost | What you need |
|---|---|---|
| **Gemini + Groq** (default) | Free tiers | A free key from [aistudio.google.com/apikey](https://aistudio.google.com/apikey) and optionally [console.groq.com/keys](https://console.groq.com/keys) |
| **Local only** | Free, offline | [Ollama](https://ollama.com) and `ollama pull qwen3:4b-instruct` |
| **Claude** | Your Claude plan | [Claude Code](https://claude.com/claude-code) installed and signed in |
| **ChatGPT** | Your ChatGPT plan | The Codex CLI installed and signed in |

Paste keys in **Sidekick → Assistant**. They go into your macOS **Keychain**, never into a file. When a free limit is hit or you're offline, Sidekick falls back to the local model if you have one.

## How to use it

| Do this | To |
|---|---|
| Hold **⌃⌥** and talk (or hold **⌥Space**) | Ask about what's on screen |
| Press **Option twice** | Open the chat bar at the top of the screen |
| Say **"Sidekick agent, …"** | Start a background task |
| **Esc** | Send the pointer back to your cursor |
| **⌘Esc** | Stop everything right now |
| Menu bar icon | Settings, history, the welcome tour, quit |

You can change the hold keys (⌃⌥, right ⌥, ⌃⇧, ⌥⌘ or fn) in **Sidekick → Companion**.

## Permissions

macOS asks for these the first time each is needed. Sidekick only captures the screen while you hold the talk key.

| Permission | Why |
|---|---|
| Microphone, Speech Recognition | Hearing your question |
| Accessibility | Finding buttons to point at, typing replies, the ⌃⌥ hold |
| Screen Recording | Seeing the screen you ask about |
| Automation (optional) | Reading the current Safari or Chrome tab |

If a switch is on but Sidekick says it's off, remove Sidekick from that list with **−**, add it again with **+**, and reopen it.

## Privacy

- Nothing runs in the background watching you. The screen is read only while you hold the talk key or send a message.
- Screenshots and your question go to the brain you picked, and nowhere else. With **Local only**, nothing leaves your Mac.
- API keys live in the macOS Keychain. Chats and memory stay in `~/Library/Application Support/Sidekick`.
- No analytics, no tracking, no account.

## Build it yourself

```bash
xcode-select --install            # once: Apple's free command line tools
git clone https://github.com/alikhankanani-del/sidekick.git
cd REPO
./scripts/build-app.sh --install  # builds, signs locally and copies to /Applications
```

`swift test` runs the test suite. `./scripts/release.sh` makes the zip and DMG for a GitHub release (see [docs/RELEASING.md](docs/RELEASING.md)).

## Project layout

```
Sources/Sidekick/       the app: companion pointer, chat bar, menu bar, settings window
Sources/SidekickCore/   no UI: screen reading, model clients, the agent loop and its safety rules
Sources/sidekick-cli/   a headless runner for testing the agent against a local model
Tests/                  swift test
scripts/                build, icon and release scripts
```

## Contributing

Bug reports and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md). Please report security problems privately, see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE). Bundled fonts are under the SIL Open Font License.
