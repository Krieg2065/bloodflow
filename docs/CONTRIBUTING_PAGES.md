# Working on BloodFlow in parallel

Read `docs/BLOODFLOW.md` first (features, rules, pipeline). This file says who changes what, so branches merge cleanly.

## Tools

- macOS: `packaging/mac/blood.sh check|test|lint|build ...`. It works on a copy without `src/win`, so it cannot compile
  Windows code. Windows code still has to be written; the integrator compiles and tests it on Windows. Keep every Windows
  binding in `src/win/`, every Mac one in `src/mac/`, behind a service in `src/platform/`. Anything else must be portable.
- See a page: build `tinydictate.flow.demo.main`, run it with `--page Dictionary --dark --db some.db
  --headless-render out.png --frames 20` and look at the picture. Check light, dark, and 900x600.
- `ui.desktop` does not compile on Windows: do not depend on it. The same goes for anything with inline `__asm__`.
- Learn the language from `blood guide`, the `ui` package README and the existing pages, not from memory.

## Where things go

- A page is `src/flow/pages/<page>.blood`: `XState`, `XMsg`, `enter_x`, `on_x`, `draw_x`. When it grows past 400 lines,
  put data access in `src/flow/<page>_store.blood` and drawing helpers in `src/flow/<page>_view.blood`.
- Shared files change little, and only by adding: `app.blood`, `view.blood`, `parts.blood`, `icons.blood`,
  `bridge.blood`, `platform.blood`. Do not reformat or rename in them.
- Database changes are new migrations at the end of `schema.blood`, never edits of an old one. Name them after the feature,
  so that two branches can be put in order when merging.
- A page never calls the system directly. It pushes a `Request` or uses a service.
- Long work (network, files, speech) never runs in the draw loop. The window stays responsive and shows progress and errors.
- No personal data, keys or dictated text in logs, tests or commits.

## Finish

Tests first for the logic, `check`, `lint` (no new advice) and all tests green, small commits (`feat: ...`), branch pushed.
Never push to main. State plainly what was not tried on a real machine.
