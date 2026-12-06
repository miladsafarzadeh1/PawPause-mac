# 🐾 Paw Pause for macOS

A menu bar app that detects when your cat walks on the keyboard and **pauses the
keyboard system-wide**, so nothing types into Slack, Terminal or anywhere else and no
key combos can fire shortcuts. Everything happens on your Mac: keystrokes are scored in
memory for 1.5 seconds and never stored or sent anywhere.

## What it does

1. **Detects.** Each key press is scored against paw patterns (below). Normal typing,
   even very fast typing, scores low. A paw landing on several keys at once scores high.
2. **Pauses.** When the score reaches the threshold, every keyboard event is held back
   before it reaches any app: typing, shortcuts, modifier keys, and media/brightness keys.
   The menu bar paw becomes a filled circle, and you get an optional sound and notification.
3. **Releases**, by any of:
   - **Auto-release**: about a second after the cat steps off and no keys are held.
     A cat parked on the keys keeps it paused until it leaves.
   - **Esc on its own**: your human override. Esc pressed together with other keys
     (a cat standing on it) doesn't count.
   - **Unlock keyboard** in the menu, or switching Cat Mode off.
   - "Stay paused until I unlock" turns auto-release off for persistent cats.

### How detection works

| Signal | Weight | Fires when |
|---|---|---|
| Paw press | 0.7 | 3+ keys go down within 40 ms and are still held |
| Wide paw | +0.4 | 4+ keys go down within 40 ms |
| Paw steps | 0.4 | 2+ separate paw landings within 1.5 s |
| Sitting on keys | 0.7 | 5+ keys held for over 150 ms |
| Parked paw | 0.4 | 3+ keys held for over 0.3 s |
| Paw roll | 0.4 | 5 different neighbouring keys pressed in a row |
| Key burst | 0.3 | 8+ presses per second |
| Same key hammered | 0.3 | one key pressed 5+ times in a row |
| No word structure | 0.3 | 10+ presses with no space, return, delete, tab or arrow |

The keyboard pauses when the signals firing together add up to the threshold
(1.0 by default; the Sensitivity slider moves it between 0.7 and 1.5). Held-key
auto-repeat never counts as typing, and key positions are physical, so it works with
any keyboard layout.

You can watch this live in **Settings → Detection**.

### Other features

- **Away mode**: arm automatically after a few minutes without input, and switch off
  again when you move the mouse or trackpad.
- **Open at login**.
- **Don't watch in these apps**: for games or stenography software that legitimately
  press many keys at once.
- **Secure Input warning**: when a password field or Terminal's Secure Keyboard Entry
  turns on Secure Input, macOS hides keystrokes from every app like Paw Pause. The menu
  tells you when that's happening.
- **Stats**: how many times it paused and how many keystrokes it stopped.

### Honest limitations

- A system-wide tap **cannot undo** characters that reached an app before the score
  crossed the threshold. Usually that's 2 to 5 characters. Raise sensitivity to pause sooner.
- Very light cats that press one key at a time are harder to tell apart from typing.
- Away mode switches off when the mouse or trackpad moves, so a cat on the trackpad can
  switch it off. Leave Cat Mode on all the time if that's your cat.

## Install

Download the latest `PawPause.dmg` from
[Releases](https://github.com/miladsafarzadeh1/PawPause-mac/releases/latest), drag Paw
Pause to Applications and open it. A setup window asks for one permission:

- **System Settings → Privacy & Security → Accessibility**: lets Paw Pause see and hold
  back keys. Click **Allow…** and switch Paw Pause on; the window comes back by itself.

On the rare Mac that refuses that alone, the window also asks for **Input Monitoring**
(Paw Pause is already added to that list, so you only flip the switch) and offers a
restart if macOS needs one.

## Build from source

Requires Xcode 16 or later. The app runs on macOS 13 Ventura and later.

1. Open `PawPause.xcodeproj`.
2. In **Signing & Capabilities**, choose your Team (a free personal Apple ID works for
   local runs). Keep the App Sandbox **off**: event taps don't work sandboxed.
3. Build and run. The app appears only in the menu bar.

To test it like a real install (recommended, because permissions behave reliably for
an app in /Applications), run:

```bash
scripts/install-local.sh --reset-permissions
```

It builds a Release copy, clears old permission entries, installs to /Applications
and launches it. Run it again without the flag after each change.

Run the detector tests (no Xcode project needed):

```bash
swift test
```

### Releasing

`scripts/release.sh` runs the tests, archives, signs with Developer ID, builds a DMG,
notarizes and staples it. The one-time setup is at the top of the script. Attach the
resulting `build/release/PawPause.dmg` to a GitHub release tagged `vX.Y.Z`. The website's
download button always points at the latest release.

## Testing without a cat

- Press 4 neighbouring keys at once (A S D F) → paw becomes a filled circle, keyboard paused.
- Type normally, as fast as you like → passes through.
- Press Esc on its own while paused → instant release.
- Open **Settings → Detection** to see the live score while you try things.
