<div align="center">

<img src="docs/images/icon.png" width="112" alt="">

# BloodFlow

**Hold two keys. Say it.**<br>
Private dictation for Mac and Windows. Your speech is recognised on your own computer.

**Alpha** · Free and open source · GPL-3.0

[**Website**](https://bloodflow-app.pages.dev) · [**Download**](https://bloodflow-app.pages.dev/#install) · [All versions](https://github.com/Krieg2065/bloodflow/releases) · [Report a problem](https://github.com/Krieg2065/bloodflow/issues)

<a href="https://bloodflow-app.pages.dev/launch.mp4"><img src="docs/images/launch.jpg" width="820" alt="Play the launch video: Own your voice."></a>

<sub>Click to play the launch video (48 seconds)</sub>

</div>

BloodFlow types what you say, right where your cursor is: in a mail, a chat, a document. There is no account, no price and
no trial. Built in [Blood](https://github.com/anomalyco/blood) by [Anomaly](https://anoma.ly), window included.

> **This is an alpha.** Things may break, and things may still change. [What was not tried yet](#not-tried-yet) is listed below.

## Get it

| | Needs | |
|---|---|---|
| **Mac** | macOS 15 or newer, Apple silicon | [Download and install steps](https://bloodflow-app.pages.dev/#install) |
| **Windows** | Windows 10 (1809) or 11, 64-bit | [Download and install steps](https://bloodflow-app.pages.dev/#install) |

Both systems warn at the first start, because the Mac app is not notarized by Apple and the Windows installer is not signed.
The website says what you will see and what to press. A system without a download there has no version yet.

Then:

1. Hold <kbd>Control</kbd> + <kbd>Option</kbd> on a Mac, or <kbd>Ctrl</kbd> + <kbd>Win</kbd> on Windows, and wait for the short sound.
2. Speak.
3. Let go. The text appears at your cursor.

## What it does

<img src="docs/images/home.webp" width="820" alt="BloodFlow's Home page with made-up sample dictations">

- **Smart formatting.** An email gets its greeting, paragraphs and sign-off on lines of their own, in Gmail and Outlook on the
  web too. "First… second… third…" becomes a list, "ten thirty" 10:30, "new line" a new line. A chat stays on one line.
- **Cleans up as you speak.** "Oh, I need to bring my dog. No, I mean my cat" becomes "I need to bring my cat". Simple rules
  work at once. For harder cases a small model runs on your computer, downloaded once (640 MB). Choose None, Light or Medium
  under Style; the original stays in the history.
- **About 75 languages**, 94 with their variants. English, Russian and Ukrainian come with the app, the others are added with a
  click. With several switched on, BloodFlow finds out which one you speak.
- **Your own words.** A dictionary for names, replacements, and phrases that become longer text.
- **Your style.** Formal, casual or very casual for each kind of program.
- **Notetaker.** Writes a meeting down: you as "Me", the computer's sound as "Others".
- **Transforms.** An AI model rewrites the selected text. Off until you choose Ollama on your computer or enter your own key
  for an online provider, which may charge you.
- **Scratchpad, history and insights**, all on your computer. AI assistants can read your notes over MCP if you allow it.

## Privacy

Speech is always recognised on your computer, and the sound of a dictation is never saved. There are no usage statistics, and
the log never contains what you said. To choose between email, chat and other layouts, BloodFlow looks at which program and,
in a browser, which site is in front. That happens on your computer; the address and title are not saved or sent. Text with
line breaks is pasted, and your clipboard is put back right after. These things do use the internet:

| What | Where | When |
|---|---|---|
| Update check | GitHub. Nothing about you is sent | Now and then; can be switched off |
| Clean-up model, more languages | Downloads from Hugging Face | Once each |
| Transforms, summaries, online clean-up | Your text goes to the AI provider you chose | Off until you set it up |
| Calendar | The address you entered | Only if you connect one |

## Updates

From version 0.5.0 on, BloodFlow updates itself. It looks for a new version now and then, downloads it in the background, and
accepts it only with a valid signature and a higher version. It installs it when you are away, never during a dictation or a
meeting. If that fails, the old app stays. You can check by hand or switch it off under Settings > Updates. Older versions
have to be updated by hand once.

## Not tried yet

- Windows: this version is built and tested automatically, the clean-up model and pasting into a browser included, but it was hardly used by hand yet.
- OpenRouter, Transforms and summaries with a real AI provider, and a real calendar.

Mixing languages: with English, Russian, Ukrainian or Italian ticked and listening on, whole sentences may change language
when there is a short pause between them. With any other language ticked as well, a dictation has one language.
Single foreign words inside a sentence are often misheard; names and terms you use a lot belong in the dictionary.

## Build it yourself

You need Blood 0.0.28 and CMake, and on a Mac Xcode's command line tools.

    packaging/mac/blood.sh check
    packaging/mac/blood.sh test
    packaging/mac/build.sh

[docs/building.md](docs/building.md) has the steps for Windows, the models and measurements.
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [docs/BLOODFLOW.md](docs/BLOODFLOW.md) explain how it works,
[docs/releasing.md](docs/releasing.md) how versions are made.

## Thanks

- [TinyDictate](https://github.com/caliperdynamics/TinyDictate) by Caliper Dynamics: BloodFlow began as a port of its version 0.3.0.
  This is not a release of that project.
- [tinyasr](https://github.com/dkaraush/tinyasr) recognises the speech, [Silero VAD](https://github.com/snakers4/silero-vad) hears when
  somebody speaks, [llama.cpp](https://github.com/ggml-org/llama.cpp) runs the clean-up model
  [Spokenly Cleanup 1](https://huggingface.co/spokenly/cleanup-1-gguf).
- [Blood](https://github.com/anomalyco/blood) by Anomaly. Anomaly did not make BloodFlow and does not endorse it.

## Licence

[GPL-3.0-or-later](LICENSE). Third-party notices: [Mac](packaging/mac/licenses/THIRD_PARTY_NOTICES.md),
[Windows](packaging/windows/THIRD_PARTY_NOTICES.md).
