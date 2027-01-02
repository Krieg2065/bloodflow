#!/usr/bin/env python3
"""What blood cannot say about this project: which part may use which, and who may touch the system. Reads the originals,
so a Mac checks the Windows code too. Usage: rules.py [ROOT]"""
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path(__file__).resolve().parents[1]

# Namespace: what it may use. A new namespace fails until it has a line here.
LAYERS = {
    "platform": "", "asr": "", "lang": "platform", "update": "platform", "ai": "platform",
    "core": "asr lang platform", "clean": "lang platform", "flow": "ai clean core lang platform",
    "assistant": "core flow update", "app": "ai asr assistant clean core flow lang platform update",
    "mac": "core platform", "win.input": "core platform", "win.shell": "platform",
    "": "app asr assistant win.input win.shell", "mac.app": "app asr assistant mac",
}
# Programs for developers. No line above may name one, so the app cannot use them.
TOOL_LAYERS = {
    "cli": "asr core lang", "flow.demo": "ai clean flow lang platform", "probe": "ai lang platform",
    "clean.bench": "clean flow platform", "app.paste_probe": "app core flow platform",
    "mac.probe": "mac platform", "mac.clean_bench": "clean.bench mac", "mac.paste_probe": "app.paste_probe mac",
    "mac.service_probe": "mac probe", "win.input.probe": "platform win.input", "win.shell.demo": "platform win.shell",
    "win.shell.icons": "win.shell", "win.clean_bench": "clean.bench win.shell",
    "win.paste_probe": "app.paste_probe win.input win.shell", "win.service_probe": "probe win.input win.shell",
}
ALL = {**LAYERS, **TOOL_LAYERS}
# Known debt: (file, name used). Only ever gets shorter; a line that is no longer needed fails too.
DEBT = set()

# Where those programs are. Everything else is in the app.
TOOLS = r"src/(tools/.+|mac/\w*(probe|bench)|win/(\w*probe|clean_bench|input/probe/\w+|shell/(demo|make_icons)))\.blood$"
SERVICES = "Hotkey|Mic|SystemAudio|Typer|Shell|Dialogs|Vault|Web|Clip|Chords|Helper|Downloads|Updater"
# (rule, pattern, files it is allowed in, why)
ONLY_IN = [
    ("system", rf"\btinydictate\.platform\.({SERVICES})\b", r"src/(app|ai|lang|platform|mac|win)/|src/main\.blood$",
     "pages and rules push a Request; only the app calls the system"),
    ("native", r"\bextern service\b|\bstd\.Unsafe\b|\bstd\.os\.Libc\b|\bstd\.ffi\.|@c_fn\b", r"src/(mac|win|asr)/",
     "native code stays behind a service in src/platform"),
    ("files", r"\bstd\.sys\.Fs\.\w", r"src/(app|asr|assistant|core|lang)/|src/flow/(files|data_store)\.blood$",
     "pages and rules do not touch files"),
    ("front-window", r"\.(window_title|web_page)\(", r"src/app/(dictation|paste)\.blood$|src/(mac|win)/",
     "a title or address is read only for the layout and as a hint to the recogniser"),
    ("keys", r"\bplatform\.Vault\.read\(", r"src/ai/provider\.blood$|src/app/(services|meeting_services|clean)\.blood$",
     "a stored key is read in few places"),
    ("stdout", r"\bstd\.sys\.Stdio\.(e?print|write_)|\bdbg\(", r"src/assistant/server\.blood$",
     "what the user said must not reach a terminal or a system log"),
]
# How often each file may sleep: the main thread pumps the talk key.
SLEEPS = {"src/app/run.blood": 1, "src/app/paste.blood": 2, "src/assistant/mailbox.blood": 1}
# Log events with text in them: the engine's own messages, BloodFlow's own sentences, and names of errors.
LOG_TEXT = {"EngineError", "CleanerModel", "Trouble"}

TOKEN = re.compile(r"""(?P<comment>//[^\n]*) | (?P<char>'(?:\\[^\n][^'\n]*|[^'\\\n])') | (?<!\w)r(?P<hashes>\#*)" | (?P<quote>") | (?P<open>\{) | (?P<close>\})""", re.X)
IN_STRING = re.compile(r'\\.|(?P<code>\$\{)|(?P<end>")', re.S)


def blank(text): return re.sub(r"[^\n]", " ", text)


def code_of(text, strings=False):
    """`text` without comments and, unless `strings`, without what is inside quotes. Lines and columns stay, and so does the
    code in "${...}". Raises ValueError where quotes or braces do not pair up: then nothing here could be trusted."""
    out, at, depth = [], 0, []  # depth: of braces, one number for each "${" we are in
    braces, in_string = 0, False
    keep = (lambda s: s) if strings else blank
    while True:
        m = (IN_STRING if in_string else TOKEN).search(text, at)
        if not m: break
        between = text[at:m.start()]
        out.append(keep(between) if in_string else between)
        at = m.end()
        if in_string:
            if m["code"]:
                out.append(m[0]); depth.append(braces); braces, in_string = 0, False
            elif m["end"]:
                out.append(m[0]); in_string = False
            else: out.append(keep(m[0]))
        elif m["comment"]: out.append(blank(m[0]))
        elif m["char"]: out.append(keep(m[0]))
        elif m["quote"]: out.append(m[0]); in_string = True
        elif m["open"]: out.append(m[0]); braces += 1
        elif m["close"]:
            out.append(m[0])
            if braces: braces -= 1
            elif depth: braces, in_string = depth.pop(), True
            else: raise ValueError(f"line {text.count(chr(10), 0, at) + 1}: a }} too many")
        else:
            end = text.find('"' + m["hashes"], at)
            if end < 0: raise ValueError("a raw string does not end")
            out += [m[0], keep(text[at:end]), '"' + m["hashes"]]
            at = end + 1 + len(m["hashes"])
    if in_string or depth or braces: raise ValueError("a quote or brace does not end")
    return "".join(out) + text[at:]


found = []


def say(path, text, at, rule, what): found.append(f"{path}:{text.count(chr(10), 0, at) + 1}: {rule}: {what}")


def owner(name):
    parts = name.split(".")
    for n in range(len(parts), 0, -1):
        if ".".join(parts[:n]) in ALL: return ".".join(parts[:n])
    return None


files = {}
for p in sorted((root / "src").rglob("*.blood")):
    path, text = p.relative_to(root).as_posix(), p.read_text("utf-8")
    try: files[path] = code_of(text)
    except ValueError as e: say(path, "", 0, "scan", f"cannot be read: {e}")
if not files: sys.exit(f"rules.py: no .blood files in {root / 'src'}")

debt, seen = set(), set()
for path, text in files.items():
    spaces = list(re.finditer(r"(?m)^namespace tinydictate(?:\.([\w.]+))?[ \t]*$", text))
    if not spaces: say(path, "", 0, "layers", "has no `namespace tinydictate...`")
    for i, m in enumerate(spaces):
        ns, start = m[1] or "", m.end()
        end = spaces[i + 1].start() if i + 1 < len(spaces) else len(text)
        seen.add(ns)
        if ns not in ALL: say(path, text, m.start(), "layers", f"tinydictate.{ns} has no line in LAYERS"); continue
        if path.endswith("_tests.blood"): continue
        if (ns in TOOL_LAYERS) != bool(re.match(TOOLS, path)):
            say(path, text, m.start(), "layers", f"tinydictate.{ns} is {'a program for developers' if ns in TOOL_LAYERS else 'part of the app'}, and this file is not")
        for use in re.finditer(r"(?<![\w.])tinydictate\.([\w.]+)", text[start:end]):
            to = owner(use[1])
            if to is not None and (to == ns or to in ALL[ns].split()): continue
            if (path, use[1]) in DEBT: debt.add((path, use[1])); continue
            say(path, text, start + use.start(), "layers", f"tinydictate.{ns or 'main'} may not use tinydictate.{use[1]}")
for path, name in sorted(DEBT - debt): say(path, "", 0, "layers", f"no longer uses {name}: take it out of DEBT")
for ns in sorted(set(ALL) - seen): say("packaging/rules.py", "", 0, "layers", f"LAYERS names tinydictate.{ns}, which is gone")

for path, text in files.items():
    if path.endswith("_tests.blood") or re.match(TOOLS, path): continue
    for rule, pattern, allowed, why in ONLY_IN:
        if re.match(allowed, path): continue
        for m in re.finditer(pattern, text): say(path, text, m.start(), rule, f"{m[0].strip()} is not allowed here: {why}")
    sleeps = list(re.finditer(r"\bClock\.sleep\(", text))
    if len(sleeps) != SLEEPS.get(path, 0):
        say(path, text, sleeps[-1].start() if sleeps else 0, "blocking", f"sleeps {len(sleeps)} times, not {SLEEPS.get(path, 0)}: the main thread pumps the talk key")
for path in sorted(set(SLEEPS) - set(files)): say("packaging/rules.py", "", 0, "blocking", f"SLEEPS names {path}, which is gone")

LOG = "src/core/log.blood"
events = re.search(r"pub enum LogEvent \{(.*?)\n\}", files.get(LOG, ""), re.S)
if not events: say(LOG, "", 0, "log", "has no LogEvent to check")
else:
    for m in re.finditer(r"(?m)^ *(\w+)\b.*\bstr\b", events[1]):
        if m[1] not in LOG_TEXT: say(LOG, files[LOG], events.start(1) + m.start(), "log", f"{m[1]} carries free text: log counts, times and codes")

# Each service needs a layer on both systems; a Mac does not compile the Windows half.
names = {m[1] for p, t in files.items() if p.startswith("src/platform/") for m in re.finditer(r"(?m)^pub service (\w+)", t)}
if names != set(SERVICES.split("|")): say("packaging/rules.py", "", 0, "services", f"SERVICES differs from src/platform: {sorted(names ^ set(SERVICES.split('|')))}")
for half in ("mac", "win"):
    has = {m[1] for p, t in files.items() if p.startswith(f"src/{half}/") and not re.match(TOOLS, p) and not p.endswith("_tests.blood")
           for m in re.finditer(r"(?m)^(?:pub )?layer [^=\n]+?: tinydictate\.platform\.(\w+)", t)}
    for name in sorted(names - has): say(f"src/{half}", "", 0, "services", f"no layer for tinydictate.platform.{name}")

manifest = code_of((root / "package.blood").read_text("utf-8"), strings=True)
for half, block in (("mac", "macos"), ("win", "windows")):
    m = re.search(rf"\b{block}: Link \{{.*?\bc_sources: \[(.*?)\]", manifest, re.S)
    listed = set(re.findall(r'"([^"]+)"', m[1])) if m else set()
    there = {p.relative_to(root).as_posix() for p in (root / "src" / half).rglob("*") if p.suffix in (".c", ".m", ".mm", ".cpp")}
    for p in sorted(listed - there): say("package.blood", "", 0, "manifest", f"{p} is in c_sources of {block} but not in src/{half}")
    for p in sorted(there - listed): say("package.blood", "", 0, "manifest", f"{p} is not in c_sources of {block}")
TRUST = "src/update/trust.blood"
version = re.search(r'(?m)^ *version: "([^"]+)"', manifest)
trusted = re.search(r'(?m)^pub const VERSION: str = "([^"]+)"', code_of((root / TRUST).read_text("utf-8"), strings=True))
if not version or not trusted or version[1] != trusted[1]:
    say(TRUST, "", 0, "manifest", f"VERSION is {trusted and trusted[1]}, but package.blood says {version and version[1]}")

print("\n".join(found) if found else f"ok: rules ({len(files)} files)")
sys.exit(1 if found else 0)
