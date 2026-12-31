#!/usr/bin/env python3
"""The formatting model on a real Windows, all the way: installs BloodFlow, lets the app fetch, check, shrink and try the
model by itself, and runs the test sets with the installed helper and that very file.

  win_model_test.py SETUP BENCH [TEST SET...]

Only on a computer without BloodFlow, such as a CI runner. BENCH is `tinydictate.win.clean_bench.main`, built.
"""
import json, os, pathlib, sqlite3, subprocess, sys, time

APP = pathlib.Path(os.environ["LOCALAPPDATA"]) / "Programs/BloodFlow"
DATA = pathlib.Path(os.environ["APPDATA"]) / "BloodFlow"


def models():
    try:
        with sqlite3.connect(f"file:{DATA / 'BloodFlow.db'}?mode=ro", uri=True, timeout=2) as db:
            return db.execute("SELECT file, bytes, fitness, pace FROM clean_models").fetchall()
    except sqlite3.Error:
        return []


def main():
    setup, bench, sets = sys.argv[1], str(pathlib.Path(sys.argv[2]).resolve()), sys.argv[3:]
    DATA.mkdir(parents=True, exist_ok=True)
    (DATA / "settings.json").write_text(json.dumps({"version": 2, "setup_done": True, "access_shown": True, "access_asked": True, "sounds": False,
                                                    "language": "en", "languages": ["en"], "check_updates": False}), encoding="utf-8")
    subprocess.run([setup, "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART"], check=True)
    subprocess.run(["taskkill", "/F", "/IM", "BloodFlow.exe"], capture_output=True)
    began = time.time()
    app = subprocess.Popen([str(APP / "BloodFlow.exe")])
    seen = ""
    while time.time() - began < 900 and not any(m[2] for m in models()):
        now = ", ".join(f"{p.name} {p.stat().st_size // 1_000_000} MB" for p in sorted((DATA / "clean-models").glob("*")))
        if now != seen:
            print(f"{time.time() - began:5.0f} s  {now}", flush=True)
            seen = now
        if app.poll() is not None:
            break
        time.sleep(3)
    found = models()
    print(f"after {time.time() - began:.0f} s the app has: {found}")
    log = DATA / "BloodFlow.log"
    print(log.read_text(encoding="utf-8") if log.exists() else "no log")
    subprocess.run(["taskkill", "/F", "/IM", "BloodFlow.exe"], capture_output=True)
    if not found or not found[0][2]:
        sys.exit("BAD: the app did not get its model ready")
    print(f"ok  the app fetched and tried its model: {found[0][2]}, {found[0][3]} ms a sentence", flush=True)
    bad = 0
    for name in sets:
        print(f"== {name}", flush=True)
        bad += subprocess.run([bench, name, str(APP / "bloodflow-clean.exe"), str(DATA / "clean-models" / found[0][0]), "cleanup1"], stderr=subprocess.STDOUT).returncode
    # The next tests want a computer without it.
    subprocess.run([str(APP / "unins000.exe"), "/VERYSILENT", "/SUPPRESSMSGBOXES"], check=False)
    time.sleep(5)
    subprocess.run(["cmd", "/c", "rmdir", "/s", "/q", str(DATA)], check=False)
    sys.exit(1 if bad else 0)


main()
