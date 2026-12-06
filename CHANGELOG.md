# Changelog

## 1.1.0

### Smarter detection
- Fast typing no longer pauses the keyboard. The detector now looks for paws (several
  keys landing within 40 ms, keys held down long, paws rolling across new keys) instead
  of things fast typists also do, such as briefly overlapping keys.
- Holding a key (arrows, delete, a letter) no longer counts as a burst of typing.
- Words like "preserve" or "were" no longer look like a paw rolling across the keys.
- The number row and punctuation keys now count as neighbouring keys.
- A key-up that macOS never delivered can no longer leave the keyboard paused for good
  or cause false alarms later. Paw Pause checks which keys are really down.

### Safer pausing
- Esc only releases when pressed on its own, so a cat standing on Esc can't unpause.
- Media, volume, brightness and other special keys are held back while paused too.
- Apps never see a key stuck down: a key that went down before the pause still gets
  its release.
- The keyboard watcher runs on its own thread, so a busy app can't make macOS switch it off.
- If a cat is still sitting on the keys when you click Unlock, it pauses again right away.

### Easier to use
- Monochrome menu bar paw: outline when off, filled when watching, filled circle while
  the keyboard is paused.
- Only Accessibility permission is needed (1.0 also demanded Input Monitoring). New setup
  window shows it live and comes back to the front once it's granted.
- Settings are remembered, and Paw Pause can open at login.
- Away mode: arm automatically when you leave the Mac, and switch off when you move the mouse.
- Choose apps where Paw Pause stays out of the way (games, steno).
- Warning when Secure Input stops Paw Pause from seeing keystrokes.
- Settings window with a live detection meter.
- Sensitivity slider now goes the intuitive way (right = more sensitive).
- Notifications are limited to one a minute while a cat paces back and forth.
- Stats: times paused and keystrokes stopped.

### Under the hood
- The project now targets macOS 13 Ventura and later, as the website promises (it was set to macOS 26.2).
- Hardened runtime enabled for notarization; release script included.
- Detector unit tests (`swift test`) and CI.
- Correctly sized app icons (the bundle is about 700 KB smaller).
