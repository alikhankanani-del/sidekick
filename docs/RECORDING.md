# Recording the README demo

The GIF at the top of the README is the first thing visitors see. Aim for 10–15 seconds, no sound needed.

1. Use a clean desktop: a plain wallpaper, no personal files, notifications off (Focus → Do Not Disturb).
2. Open System Settings → Appearance (an easy, familiar target).
3. Start recording a 1280×800 area with ⌘⇧5 → Record Selected Portion.
4. Hold ⌃⌥ and ask "how do I turn on dark mode?". Let Sidekick answer and point. Release, wait two seconds, stop.
5. Convert to a small GIF (needs `brew install ffmpeg gifski`):
   ```bash
   ffmpeg -i demo.mov -vf "fps=15,scale=900:-1" frames%04d.png
   gifski --fps 15 --width 900 -o docs/images/demo.gif frames*.png
   ```
   Keep it under 8 MB so GitHub shows it inline.
6. Uncomment the GIF line near the top of README.md.

Also make a 1270×760 still for Product Hunt and a 1200×630 social card for X and Reddit link previews.
