# Smart formatting

What happens to a dictation between recognition and the user's text field, and why it is built this way. Written for version 0.6.0.

## In short

Rules do everything that can be certain: layout, spoken marks, numbers. A small model on the computer only decides what
rules cannot: which words were a slip. A guard compares its answer with what was said. Whatever is late, refused or
broken costs only the model's help; the rules' version goes in.

recognised > replacements, snippets, spellings > spoken marks > fillers and slips > model, if needed > guard > numbers > layout > style > pasted or typed

| Step | Where |
|---|---|
| Spoken marks and line breaks | `src/flow/marks.blood` |
| Fillers, stutters | `src/flow/cleanup.blood`, `spoken.blood` |
| Numbers, times, money, spoken addresses | `src/flow/numerals.blood` |
| Lists, paragraphs | `src/flow/layout.blood` |
| Emails | `src/flow/letter.blood` |
| Shorter phrases (Medium) | `src/flow/brevity.blood` |
| What the text is for | `src/flow/apps.blood`, `sites.blood` |
| Model and guard | `src/clean/` |
| Getting it into the program | `src/app/paste.blood` |

## Levels

- **None**: the words as recognised. Spoken marks still work.
- **Light**, the default: fillers, stutters and taken-back words go; emails, lists, paragraphs, times and amounts are set out.
- **Medium**: also shortens a fixed list of roundabout phrases, English only.

Whoever had switched the clean-up off has None.

## What the kind of program changes

| Kind | Layout |
|---|---|
| Email | Greeting and sign-off on lines of their own; paragraphs and lists. The style Casual puts the text right under the greeting, Very casual beside it |
| Chats, personal and work | One line, no lists. A line break only when it is spoken. One or two sentences lose their final full stop unless a style is chosen |
| Documents and everything else | Paragraphs and lists |
| AI programs | Fillers go, no layout, no number forms, no model |
| Terminals, code editors, spreadsheets | As AI programs, and never a line break |

In a browser the website decides. On the Mac its address is read through Accessibility; without one, and always on Windows,
the window's title. Address and title are looked at when a dictation begins and dropped at once. Only the kind is used and,
as before, counted in the history. Nothing of it is logged. A page whose title does not name its site counts as "everything else".

## Line breaks

A typed line break is the Enter key, and Enter sends a chat message or runs a command. So a line break is never typed. A
text that has one is pasted in one go. The clipboard is kept before and put back 0.6 s later, unless something newer is on
it. Where it cannot be kept, the text goes in on one line.

## The guard

It accepts an answer only when nothing but slips is gone, and nothing is new but punctuation, capitals, number forms, and
line breaks or list marks that were announced. New or lost names, numbers, dates, addresses and negations, and answers to the
dictation, are refused. Two measures count: cases right, and changed meanings. The second must be 0.

## Which model

Measured in December 2026 on the 77 tuned cases (`tests/format/tuned.tsv`), each model alone in its own prompt form, on an
Apple M4 with its graphics chip. "Right" means words and layout; "words" counts the words only.

| Model | Right | Words right | Median | Remark |
|---|---|---|---|---|
| Spokenly Cleanup 1 | 44 | 57 | 129 ms | no layout; the same with its fields for app, site and tone |
| stream-1-mini | 56 | 62 | 111 ms | rewrote "first" as "1st", odd paragraphs |
| s1-mini | 55 | 65 | 99 ms | damaged German |
| localflow-clean | 54 | 63 | 113 ms | changed names, broke other languages |
| openwhispr-text-edit 0.8b / 2b / 4b | 53 / 57 / 61 | 65 / 70 / 71 | 132 / 270 / 569 ms | |
| speakoflow-mini | 49 | 61 | 229 ms | |
| herald-cleanup | 48 | 63 | 318 ms | |
| utter-mini | 35 | 45 | – | changed names |
| **Rules, Spokenly Cleanup 1 and guard** | **75** | | **0 ms for most, 205 ms when asked** | 0 changed meanings |

No model alone came near the rules with the model we already had. It stays: Apache-2.0, seven languages, already on the
users' disks.

### The whole pipeline, measured

Rules, model and guard together, 31 December 2026. "Unseen" is `tests/format/unseen.tsv`, run once after the rules were done.
The wait counts only texts that go to the model: 17 of the 77 tuned and 6 of the 43 unseen ones.

| Computer | Tuned | Unseen | Wait, median | Wait, longest |
|---|---|---|---|---|
| Mac, M4, graphics chip | 75 of 77 | 41 of 43 | 0.2 s | 0.6 s |
| Mac, M4, processor only | 75 of 77 | 42 of 43 | 0.3 s | 0.8 s |
| Windows on GitHub, 2 cores (4 threads) of an AMD EPYC, no graphics card | 74 of 77 | 41 of 43 | 0.8 to 1.3 s in two runs | 2.4 and 3.5 s |

In the app a text waits 2.5 s at most, a little more when it is long; then the rules' version goes in.

No meaning was changed in any of them, nor in the 123 older cases of `tests/clean/cases.tsv` (121 right). What was missed stayed
as it was said, or got other punctuation. On the Windows machine the installed app had its model ready 33 s after its first start,
on a very fast connection.

## Why Windows had no model in 0.5.0

The app looks for its helper program in its own folder. It took that folder with a function that knows only `/`, so on
Windows it looked in the folder it had been started from. Started from anywhere else, it never fetched the model, and said nothing. A GitHub
machine with the published 0.5.0 showed it. The Home page and the log now tell every step, and the Windows test starts the app
from another folder.

## Left out, and why

- **Free rewording at Medium.** We tried a 2B chat model (Qwen3.5-2B). It shortened well, but it also began to carry out
  dictated requests ("write a poem…", "translate this…"). The guard stopped those, but it would have been the only thing in the
  way. It also took 3.1 s a sentence without a graphics card on a fast Mac. An AI provider of the user's own can reword
  through Transforms.
- **Text around the cursor.** Capitals and spaces follow the dictation before, as in earlier versions, but not text that was
  there already. Reading it safely differs from program to program and would be a version of its own.
- **Website addresses on Windows.** Reading them means switching on each browser's accessibility tree, which slows it down. The
  titles of the common mail, chat and AI sites are enough.
- **Undo in place.** The original is on the Home page, to copy or insert.

## Measuring

    clean-bench tests/format/tuned.tsv HELPER MODEL cleanup1 [light|medium] [cpu]

Build `tinydictate.mac.clean_bench.main` or `tinydictate.win.clean_bench.main` first. `tests/format/unseen.tsv` was written before any tuning and
only run at the end. `tests/win_model_test.py` lets the installed app fetch its model on Windows and measures it there.
`tests/paste_test.py` pastes into a real browser.
