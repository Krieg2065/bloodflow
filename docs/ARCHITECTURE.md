# BloodFlow in Blood

Hold a key, speak, words appear at the cursor. Port of caliperdynamics/TinyDictate v0.3.0 (Swift, macOS)
to Blood, for Windows x64 first and macOS arm64 second. GPL-3.0-or-later. The speech engine is
`tinyasr` (Rust, static library); everything else is Blood.

| Folder | Owner | Contents |
|---|---|---|
| `src/platform/` | integrator | OS interfaces. Do not edit; ask for changes in your report |
| `src/asr/`, `src/core/` | core | Engine wrapper, transcript, live diff, spacing, settings, vocabulary, log |
| `src/win/input/` | win-input | `Hotkey`, `Mic`, `Typer` layers |
| `src/win/shell/` | win-shell | `Shell` layer: tray, HUD, sounds, dialogs, icon |
| `src/mac/` | mac | All macOS layers, app bundle and CI workflow |
| `src/update/`, `src/app/updates.blood` | core | Updates: what is trusted, and when one is installed; see `releasing.md` |
| `src/tools/` | core | Programs for developers: benches, probes, the demo window. Not in the app |
| `src/main.blood`, `package.blood` | integrator | Main loop and manifest |

Rules
- Blood first. A C file (Objective-C on Mac) is allowed only where Blood cannot do it (for example a callback without a
  context pointer), kept tiny, with a comment saying why.
- The keyboard hook thread must never block: Windows silently removes slow hooks.
- Recognition runs off the main thread. The main thread pumps `Shell.poll` and `Hotkey.poll`.
- Never log or store dictated text, window titles or clipboard contents.
- Never type into a secure field or after focus changed.
