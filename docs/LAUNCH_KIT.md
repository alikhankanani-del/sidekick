# Sidekick launch kit

Everything you need to publish and announce Sidekick. Nothing here has been posted or pushed yet.
The repo is set up for **github.com/alikhankanani-del/sidekick** (the account exists and that repo name was still free on 28 Nov 2026).

---

## 1. Before you publish (must do, in this order)

### Decide
- [x] **GitHub account:** `alikhankanani-del`. **Repo name:** `sidekick`. All links in the repo already point to github.com/alikhankanani-del/sidekick.
- Note: at least one other product is called "Sidekick" (a web browser), so you may want to say **Sidekick for Mac** in posts so people find the right one.
- [ ] **License.** The repo has **MIT** ready (simplest, most popular, lets anyone reuse the code, including in paid apps). Alternatives:
  - **GPL-3.0** if you want anyone who ships a modified version to open-source it too (stops someone selling a closed copy).
  - **Keep MIT** if you want the most contributors and stars. My recommendation: MIT, because your paid product is the separate Dock app, not this one.
- [ ] **Your public name and email.** Fill in `YOUR NAME` in `LICENSE` and `MAINTAINER_EMAIL` in `CODE_OF_CONDUCT.md` and `SECURITY.md`. A separate email (not your personal one) is a good idea.

### Fix up the repo
- [x] **Commit author:** set to `alikhankanani-del` with GitHub's private noreply address, so no personal email or Mac name is published.
- [ ] **Bundle id.** Change `local.sidekick.companion` in `Resources/Info.plist`, `scripts/build-app.sh` and `Sources/Sidekick/KeychainStore.swift` to something you own, like `com.yourname.sidekick`. It can't change later without people losing settings and keys.
- [ ] **Demo GIF.** Record it (docs/RECORDING.md, about 15 minutes) and uncomment it in the README. This matters more than anything else on the page.
- [ ] **Try a clean install.** Build the release, copy the DMG to another Mac or a new macOS user account, and install it following README steps exactly.

### Signing (no Apple account yet)
- Releases are **ad-hoc signed**, so people see "Apple could not verify…" once. The README and docs/INSTALL.md already explain how to get past it on macOS 14 and 15+. Mac-app communities are used to this for open-source apps, so it is fine for launch.
- Side effect: macOS may forget permissions after each update. Also documented.
- **When to pay the $99/year:** once people actually use it (for example 500+ downloads or steady issues from real users). Then follow docs/RELEASING.md "Signing and notarization", which is already wired into `scripts/release.sh`.

### Publish (exact commands)
```bash
# 1. GitHub's command line tool isn't on this Mac yet. Install it (I can do this for you when you say go):
#    download the macOS .pkg from https://github.com/cli/cli/releases/latest and open it.
#    Then sign in once (opens your browser, choose the alikhankanani-del account):
gh auth login

# 2. Create the public repo from this folder and push
cd ~/Documents/Sidekick-Companion
gh repo create alikhankanani-del/sidekick --public --source . --push \
  --description "An AI companion next to your Mac's cursor: ask out loud, it answers and points at things."

# 3. Build the release files
./scripts/release.sh

# 4. Tag and publish the first release
git tag v0.1.0
git push origin v0.1.0
gh release create v0.1.0 release/Sidekick-0.1.0.dmg release/Sidekick-0.1.0.zip \
  --title "Sidekick 0.1.0" --notes "First public release. Not notarized yet: see the README for the one-time 'Open Anyway' step. SHA-256: $(cat release/SHA256SUMS.txt | tr '\n' ' ')"

# 5. Repo settings worth turning on
gh repo edit --enable-discussions --add-topic macos,swift,ai,assistant,accessibility,menubar-app
```
Then on github.com: Settings → General → Social preview → upload the 1200×630 card. Check the Actions tab shows a green build.

### Last checks
- [ ] Never paste API keys in an issue, screenshot or video. In the demo, the settings window must not show a key.
- [ ] The secret scan before publishing found no keys or personal paths in the repo. Run it again after you edit anything:
  ```bash
  cd ~/Documents/Sidekick-Companion
  git grep -nE "AIza[0-9A-Za-z_-]{30,}|sk-[A-Za-z0-9_-]{20,}|gsk_[A-Za-z0-9]{20,}|ghp_|BEGIN .*PRIVATE KEY" || echo "clean"
  ```

---

## 2. Launch posts

Post on a **Tuesday–Thursday morning, US Eastern time**. Stagger them: Show HN and Reddit on day 1, X the same day, Product Hunt a week later once the README has a GIF and you've fixed the first round of bugs. Reply to every comment on day 1.

### X (Twitter): thread

**Post 1 (with the demo GIF attached)**
> I built an AI that lives next to your Mac's cursor.
>
> Hold ⌃⌥, ask "where's the dark mode setting?" and it answers out loud, then flies over and points at it.
>
> Free, open source, and it can run fully offline. 🧵

**Post 2**
> Press Option twice and a chat bar drops from the top of whatever screen you're on.
>
> Say "write a reply saying I'll be late" and it types it right where your cursor is. ⌘Z undoes it.

**Post 3**
> Pick your brain: Gemini/Groq free tiers, a local model through Ollama, or the Claude or ChatGPT plan you already pay for.
>
> Keys stay in your Keychain. The screen is only read while you hold the key.

**Post 4**
> It's MIT licensed, written in Swift, 100% native.
>
> Download: github.com/alikhankanani-del/sidekick
>
> I'd love to hear what you'd want it to point at.

### Reddit: r/macapps

**Title:** `[Open Source] Sidekick: hold a key, ask about your screen, and an AI pointer answers out loud and points at things`

**Body:**
> Hi r/macapps, I'm the developer. Sidekick is a small companion that sits next to your cursor.
>
> **What it does**
> - Hold ⌃⌥ and ask a question about what's on screen. It answers out loud and points at the button or setting you need.
> - Press Option twice for a chat bar at the top of the screen.
> - "Write a reply saying…" types the text where your cursor is.
> - Can run small background tasks, and always asks before anything risky (sending, buying, deleting, passwords).
> - Works across multiple monitors.
>
> **Price:** free and open source (MIT). It uses free API tiers (Gemini, Groq), a local Ollama model, or your existing Claude/ChatGPT plan.
>
> **Privacy:** no account, no analytics. The screen is only captured while you hold the key, keys live in the Keychain.
>
> **Heads up:** it isn't notarized yet (I'm a solo dev without the $99 Apple account), so the first open needs "Open Anyway" in Privacy & Security. Steps are in the README, or you can build it from source in one command.
>
> Requires macOS 14+ on Apple silicon.
>
> GitHub + download: github.com/alikhankanani-del/sidekick
>
> Feedback very welcome, especially bugs on multi-monitor setups.

(Check the subreddit's current rules and flair before posting. Say you're the developer, as above.)

### Hacker News: Show HN

**Title (80 characters max):** `Show HN: Sidekick – an open-source AI pointer that lives next to your Mac's cursor`

**URL:** your GitHub repo.

**First comment (post it yourself right after submitting):**
> Hi HN. I wanted help with the Mac that didn't mean copy-pasting screenshots into a chat window, so I built a companion that sits next to the cursor. You hold ⌃⌥ and ask; it reads the screen through the Accessibility tree and OCR (plus a screenshot for vision models), answers in a sentence or two of speech, and points at the element it's talking about.
>
> A few details that might be interesting:
> - The model replies with tags like [POINT:12] that refer to numbered elements from the Accessibility tree, so the pointer lands on real UI frames rather than guessed pixels. For unlabeled icons it falls back to normalized screenshot coordinates and snaps to the nearest element.
> - Positions are handled per display (different sizes and scale factors, and hot-plugging a monitor).
> - Background tasks go through a policy layer that always asks before sending, buying, deleting, typing passwords or running commands.
> - It's Swift with SwiftPM only, no Xcode project, and builds with just the Command Line Tools.
>
> Brains: Gemini/Groq free tiers, local Ollama, or Claude Code / Codex if you already pay for those plans.
>
> It isn't notarized yet, so the first launch needs "Open Anyway". Happy to answer anything about the screen reading or the pointing.

### Product Hunt

- **Name:** Sidekick
- **Tagline (60 chars max):** `An AI companion that points at things on your Mac`
- **Description (260 chars max):**
  > Hold a key and ask about anything on your screen. Sidekick answers out loud and flies over to point at the button you need. Press Option twice to chat. Free and open source, works with free AI tiers, a local model, or your Claude/ChatGPT plan.
- **Topics:** Mac, Artificial Intelligence, Open Source, Productivity
- **Gallery:** the demo GIF first, then: pointing at a setting, the chat bar, the settings window, a multi-monitor shot. 1270×760 each.
- **Maker comment:**
  > Hey Product Hunt 👋 I built Sidekick because I kept screenshotting my screen into chat apps just to ask "where is this setting?". Now I hold a key and ask, and a little pointer shows me.
  >
  > It's free and open source. You can run it on free API tiers, fully offline with Ollama, or with the Claude or ChatGPT plan you already have.
  >
  > I'd love to know: what would you want it to point at first?

---

## 3. What to send friends

**Short text message**
> Hey! I just released my first Mac app, Sidekick. You hold a key, ask a question about what's on your screen, and it answers out loud and points at the thing. It's free. Would you try it for 5 minutes and tell me what's confusing? github.com/alikhankanani-del/sidekick

**If they're happy to help more**
> Thank you for trying it! Three things would help me a lot:
> 1. Tell me the first moment you got stuck or confused (that's the most useful feedback there is).
> 2. If you like it, a star on GitHub helps other people find it.
> 3. When it goes up on Product Hunt next week I'll send you the link. An upvote and a short honest comment there make a big difference.
>
> Please don't upvote from accounts made the same day, it gets launches penalized.

---

## 4. After launch: a concrete scaling plan

### Week 1: launch and listen
- Day 1: Show HN, r/macapps, X thread. Answer every comment within a few hours.
- Fix the top 3 bugs people hit and ship **0.1.1** within the week. A fast fix release builds a lot of trust.
- Turn repeated questions into README FAQ entries.
- Track: GitHub stars, release downloads (`gh release view v0.1.0 --json assets --jq '.assets[] | {name, downloadCount}'`), issues opened.

### Week 2: Product Hunt and second wave
- Launch on Product Hunt (12:01 AM Pacific, Tuesday–Thursday) with the GIF and gallery.
- Post short screen recordings: one feature each ("it explains error messages", "it walks you through a form"). These do better on X, TikTok and YouTube Shorts than one long video.
- Submit to: r/MacOS (as a "what I built" post), r/opensource, r/LocalLLaMA (the offline Ollama angle), macOS-focused blogs and newsletters, and awesome-lists on GitHub (open-source mac apps, awesome-macos).

### Month 1: make it easy to keep
- **Pay the $99 Apple Developer fee** once there are real users, then notarize (docs/RELEASING.md). This removes the biggest drop-off: the scary first-open warning.
- Add **Sparkle auto-updates** right after notarization, so fixes reach people.
- Label 5–10 `good first issue` items; first-time contributors become your best promoters.
- Turn on **GitHub Sponsors** (and/or Buy Me a Coffee) with a link in the README and the app's About section.

### Months 2–3: turn attention into income
- **Cross-sell the Dock app.** Sidekick (free, open source) builds the audience; the Dock app (working name Ledge) is the paid product. Add a small "More from the maker" link in Sidekick's menu and README once it is on sale.
- **Sidekick Pro (optional, later):** keep the core free and open source, and charge for convenience instead: a hosted brain so people don't need API keys, synced memory, and premium voices. Sell through Lemon Squeezy (it handles tax), as in your earlier launch plan.
- **Localize** the prompts and UI into 2–3 languages where Mac users are large (Spanish, German, Japanese). Each opens a new set of communities.

### What to measure each week
| Metric | Healthy early sign |
|---|---|
| Downloads per release | Growing week over week |
| Stars | 100 in week 1 is a good open-source Mac launch; 1,000 gets you onto "trending" lists |
| Issues from strangers | Means real use |
| Returning users | Ask in a GitHub Discussion poll: "Do you still use it after a week?" |

### When things break
- Pin a GitHub issue "Known issues in 0.1.x" so people stop filing duplicates.
- Never ask users to send logs that might contain keys or screen content without telling them to check first.
