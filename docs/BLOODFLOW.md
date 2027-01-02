# BloodFlow

A private, local dictation app with a full window, for Windows and macOS.
Written in Blood on its own `ui` package. Speech stays on this computer (tinyasr).

## Rules

- No other product's name, logo, photos or illustrations in the app. Banners and pictures are our own, drawn in code. Fonts are bundled only with an open licence.
- Never show a number, tip or status that is not real. No fake data outside tests and `--demo`.
- Nothing leaves the computer unless the user sets up a service that needs it, and the screen says what is sent.
- Left out, because they only make sense for a hosted, paid service: paid plan, invites, referral month, speed ranking
  against other people. Sharing with a team is a file: export and import.
- Every page works in light and dark, from 900x600 up, with keyboard, and has empty, loading and error states.
- One window, one process with the tray app. Closing the window keeps dictation running; opening it must be quick.
  With the window closed, memory stays about what it was before (80 MB).
- Files under 400 lines where possible, tests first, `blood check`, `blood test` and lint pass.

## Pages

| Page | What it does |
|---|---|
| Home | Greeting with the talk key, today's dictations (time, text; copy, retry, delete), search, totals: words, notes, day streak |
| Notetaker | Records a meeting (microphone and computer sound), live transcript, own notes, summary; past notes, folders, import |
| Insights | Streak calendar, words dictated, words per minute, use per app, most used words, meeting hours |
| Dictionary | Names and terms, and replacements ("btw" to "by the way"); search, sort, import, export |
| Snippets | Say a phrase, get saved text; search, sort, import, export |
| Style | Per kind of app (personal, work, email, other): formal, casual, very casual; smart formatting: None, Light, Medium, with simple rules, a small model on this computer, OpenRouter or the AI provider |
| Transforms | Rewrite the selected text with a prompt and a hotkey: Polish, Prompt Engineer, own ones; automatic after dictation |
| Scratchpad | Quick notes: dictate or type, search, reopen |
| Settings | Talk key, microphone, language, sounds, start at login, theme, AI provider, integrations, privacy, data |
| Help | How to use it, shortcuts, log folder, licences |

## Services

- **AI provider** for Transforms and summaries: Ollama on this computer, or Anthropic, OpenAI-compatible or OpenRouter with
  the user's own key. Off until set up. Keys go in the system's credential store, never in a file or the log.
- **Calendar**: a private iCal address (Google, Outlook, Apple all offer one), so no account connection is needed.
- **MCP**: `BloodFlow.exe mcp` serves dictations, notes and meetings to AI tools over stdio, read-only unless allowed.

## Permissions on the Mac

- Nothing asks at start. While Accessibility is missing, Home and Settings begin with a card that explains it
  (`src/flow/access_view.blood`), the menu's first row says so and the menu bar shows a lock. The window opens by itself for
  this once ever, not at each start.
- Only the card's button asks (`App.ask_access`). The first press also has macOS show its own request, once ever
  (`access_asked` in the settings; versions before 0.4.1 asked at each start, so there it counts as shown). Later presses
  open the list in System Settings.
- The app looks every two seconds and the card turns to "Ready". From macOS 27.3 on only a new process notices: a
  short-lived one looks, every two seconds after the button or while System Settings is in front, else every 30 seconds.
  Then the app starts itself again once, with its window if that was open, but not during a dictation or a meeting.
- macOS binds the permission to the app's signature. An entry from an older build stays switched on in the list and does
  nothing. No public call tells this from "never allowed", so the card always names the way out: remove it and add it again.
- The microphone is asked for at the first dictation or meeting, the computer's sound at the first meeting.
- Remote control (RustDesk and others) posts the talk key as events of another program. They are accepted from any source
  and only BloodFlow's own typing is left out. The two keys of Ctrl + Option are also remembered by key code, because the
  second event may not mention the first. Events sent without any modifier flag cannot be told from a release and do nothing.
- `tests/mac/run.sh keys` tests this with made-up events and a made-up system: nothing is posted, asked or opened.

## Meetings

- Two sounds, never mixed: the microphone is "Me", the computer's sound is "Others". On Windows the latter is WASAPI
  loopback, on the Mac a Core Audio process tap. Either may be missing; the page then says so and the other goes on.
- Sound goes to the recogniser in memory and is gone. Each line is written to the database when it is recognised, and a
  meeting left open by a crash is closed at the next start. Dictation waits while a meeting runs.
- A recording is never without a visible way to stop it: during a meeting a click on the indicator, the menu's "Open
  BloodFlow" or starting the app again brings the window forward, on the recording. On the Mac the app is in the Dock and
  in Cmd-Tab while its window is open; a menu-bar app would not get the front back after a permission prompt.
- On the Mac the page covers the title bar. The top bar is placed by the measured window buttons (`Shell.window_buttons`):
  same middle, ours after them, at the left margin in full screen. Its empty part drags the window; a double click there
  does what System Settings says for title bars. On Windows the bar is the page's own, below the system's.
- Stop closes both sources at once. The last words may take 15 seconds without a sign of life from the recogniser, then
  the meeting closes with what was heard. On the Mac the tap opens beside the main thread, because macOS may ask first.
- A source that is refused or sends only zeros is told on the page within about five seconds, with a button to the
  system's privacy settings. macOS has no public question for the computer's sound, so `permissions.m` asks a private one
  and does without it when it is gone. The log keeps the loudest moment of each source and the number of lines.
- The recogniser gives no text at all for speech in another language than the chosen one. After 20 seconds of loud sound
  without a line the page says so and names the language.
- `tests/mac/run.sh meeting` records made-up speech through the Mac's own sound code, recogniser and database.
- `tests/mac/run.sh` tests the Mac's window, indicator and sound code by itself (Core Audio is played there).
  `tests/mac/run.sh bar FOLDER` clicks, drags and photographs the top bar of a real window with made-up rows.
- `src/app/meeting_services.blood` connects the calendar and the summaries. The calendar's address stays in the key
  store: the app fetches the file and the page only gets its text. A summary goes to the AI provider from Settings,
  which the page names before anything is sent.

## Languages

- `src/lang/catalogue.blood` lists every language and the packs that hold them, with size and SHA-256 at one pinned
  revision. `src/lang/library.blood` fetches them one after the other into `languages/` of the data folder: HTTPS, to
  a temporary file, no more bytes than expected, sum checked, unpacked with a limit, renamed. Nothing else is loaded.
- The user ticks languages (`Settings.languages`) and either fixes one (`language`) or lets BloodFlow listen (`detect`).
- With detection a dictation begins in the last language. After 1.5 seconds of speech, and later again, `tinylid` weighs
  the ticked languages (`src/core/judge.blood`). Only a clear lead changes the language; then all the sound so far is
  recognised again. Live text waits up to 3.5 seconds for the first verdict. At the end the whole recording is
  weighed once more. Under a second of speech the last language stays.
- The language may also change on the way (`Talk` in `src/core/judge.blood`). At each pause of about half a second the
  stretch before it is weighed and, when one language is far ahead, settled. When what follows is clearly another
  language, the settled part is recognised once more by itself and keeps that text, and the rest starts afresh in the
  new language. Without a pause, or with under 2.5 seconds of speech, nothing changes. After two minutes the language
  is fixed. This works between English, Russian, Ukrainian and Italian. With any other language ticked, German too,
  the language is chosen once for the whole dictation: the detector takes some German phrases for English.
- A text in several languages gets only the text rules that fit all of them, and no clean-up model.
- Not in use: `src/asr/lean.blood` can make English words likelier inside a Russian or Ukrainian sentence. It is off
  (`LEANS_TO_ENGLISH` in `src/core/rack.blood`), because a few plain sentences came out worse with it.
- At most two packs are in memory (`src/core/rack.blood`).
- Text rules made for English, Russian and Ukrainian do not run in other languages, and scripts without capitals or
  spaces are left alone: `rules_language_tests.blood`, `continuation_tests.blood`.

## Clean-up

Layout, levels, websites and line breaks are in [formatting.md](formatting.md).

- Three steps, each optional and each safe without the next: rules (`src/flow/cleanup.blood`, `spoken.blood`), a model
  for sentences that look as if something was taken back or said twice (`src/clean/need.blood`), and a guard
  (`src/clean/guard.blood`) that refuses an answer with words, numbers or names nobody said, or without some that were.
- A text never waits long: 2.5 seconds, a little more for long ones, then it is typed as the rules left it. A late answer
  is dropped. The history keeps what was heard.
- The model runs in a program of its own, `bloodflow-clean` (`helper/`, llama.cpp), over stdin and stdout, without a port.
  It starts when the talk key goes down and ends after five idle minutes, with the app, or when it hangs; after three
  troubles in a row it stays off until the settings change. Model files are never opened by the app itself, and on the
  Mac the helper shuts itself off from the network and from writing files.
- Spokenly Cleanup 1 is fetched unasked, once, not over a metered connection, only if a ticked language is one it knows.
  Cancelled or removed means never again unless asked. Pinned revision, size and SHA-256; the helper then makes the
  smaller Q4_K_M version and the large file goes.
- Any other GGUF model comes by Hugging Face link (one file, public, pinned to the commit that was looked at) or from the
  disk, where it stays. Eight sentences show whether it is suited. It gets our instructions through its chat template.
- With OpenRouter or the AI provider the dictated text is sent there, and the page says so. No local model is started.
- `tests/clean/*.tsv` with `src/tools/bench.blood` measures a model. "Meaning changed" must be 0.

## Text pipeline after recognition

recognised text > replacements, snippets > spoken marks > fillers, repeats, corrections > model, if needed > guard > numbers > layout > style > (transform, if automatic) > typed or pasted.
Everything but the model and the transform is pure Blood, local and instant.
