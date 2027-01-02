#!/usr/bin/env python3
"""Lets no new lint finding in. Reads `blood lint --json` from stdin and compares it with a list of what is known. What is
on the list and fixed has to leave it. Usage: blood lint --json | baseline.py LIST [--write]"""
import collections
import json
import pathlib
import sys

if len(sys.argv) < 2: sys.exit(__doc__)
known_at = pathlib.Path(sys.argv[1])
text = sys.stdin.read()
report = None
try:
    report = json.loads(text)
    now, where = collections.Counter(), {}
    for f in report["findings"]:
        k = f"{f['rule']} {f['def_name']}"
        now[k] += 1
        where.setdefault(k, []).append(f"{f['span']['file']}:{f['span']['line']}: {f['severity']} {f['rule']}: {f['message']}\n    fix: {f['suggestion']}")
except (ValueError, KeyError, TypeError):
    # Not a report: blood says why it could not make one.
    why = text
    if isinstance(report, dict): why = "\n".join(map(str, report.get("diagnostics") or [])) or str(report.get("message") or text)
    sys.exit((why.strip() + "\n" if why.strip() else "") + "lint could not run: see above, or try `packaging/mac/blood.sh check`")

if "--write" in sys.argv[2:]:
    known_at.write_text("".join(f"{n} {k}\n" for k, n in sorted(now.items())), "utf-8")
    print(f"wrote {sum(now.values())} known findings to {known_at.name}")
    sys.exit(0)

known = collections.Counter()
try:
    for line in known_at.read_text("utf-8").splitlines():
        if not line.strip(): continue
        n, k = line.split(" ", 1)
        known[k] = int(n)
except OSError as e: sys.exit(f"lint: {known_at} cannot be read: {e.strerror}")
except ValueError: sys.exit(f"lint: {known_at.name}: not `COUNT RULE NAME`: {line}")

bad = False
for k in sorted(now):
    if now[k] > known[k]:
        bad = True
        print("\n".join(where[k]))
        print(f"    {now[k]} of these, {known[k]} known")
for k in sorted(known):
    if now[k] < known[k]:
        bad = True
        print(f"{known_at.name}: '{k}' is down to {now[k]}: lower its number or delete the line")
print("lint: not as in the list, see above" if bad else f"ok: lint, {sum(known.values())} known findings left")
sys.exit(1 if bad else 0)
