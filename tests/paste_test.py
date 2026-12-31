#!/usr/bin/env python3
"""Real pastes into a real browser: do formatted texts keep their lines, and is Enter never pressed?

  paste_test.py PROBE BROWSER

PROBE is `tinydictate.mac.paste_probe.main` or `tinydictate.win.paste_probe.main`, built. BROWSER is a Chromium browser; it is
started with an empty profile of its own. The pages come from this computer, under the names of a mail and a chat site.
Do not touch keyboard or mouse meanwhile. On a Mac the terminal needs the Accessibility permission.
"""
import http.server, json, pathlib, subprocess, sys, tempfile, threading, time

MAIL = "Hi Anna, um, thank you for the plan. We need three things. First, the key. Second, a van. Third, a free day. Best regards, Tom."
MAIL_LINES = ["Hi Anna,", "", "Thank you for the plan. We need three things:", "1. The key", "2. A van", "3. A free day", "", "Best regards,", "Tom"]
CHAT = "Two things. New line. Bring the key."
FIELDS = {
    "rich": '<div id=f contenteditable role=textbox aria-multiline=true style="min-height:200px;border:1px solid"></div>',
    "plain": '<textarea id=f rows=20 cols=80></textarea>',
}
# name, address, window title, field, said, lines wanted, kind
CASES = [
    ("email, rich text", "mail.aol.com", "Inbox - tom@example.com - Gmail", "rich", MAIL, MAIL_LINES, "Email"),
    ("email, plain text", "mail.aol.com", "Inbox - tom@example.com - Gmail", "plain", MAIL, MAIL_LINES, "Email"),
    ("email typed while speaking, rich text", "mail.aol.com", "Inbox - tom@example.com - Gmail", "rich", MAIL, MAIL_LINES, "Email"),
    ("email typed while speaking, plain text", "mail.aol.com", "Inbox - tom@example.com - Gmail", "plain", MAIL, MAIL_LINES, "Email"),
    ("slow email typed while speaking, rich text", "mail.aol.com", "Inbox - tom@example.com - Gmail", "rich", MAIL, MAIL_LINES, "Email"),
    ("chat, spoken line break", "web.webex.com", "general - Acme - Slack", "rich", CHAT, ["Two things.", "Bring the key."], "Work"),
    ("chat, one line", "web.webex.com", "general - Acme - Slack", "rich", "Hi Anna, thank you for the plan. See you at noon.", ["Hi Anna, thank you for the plan. See you at noon"], "Work"),
]
PAGE = """<!doctype html><meta charset=utf-8><title>%s</title>%s<script>
const f = document.getElementById('f'); let enters = 0, before = 0;
// Line by line as they stand in the field: innerText counts an empty one twice.
function lines() { return [...f.childNodes].map(n => n.textContent).join('\\n'); }
f.addEventListener('keydown', e => { if (e.key === 'Enter') enters++; });
f.addEventListener('beforeinput', e => { if (e.inputType === 'insertParagraph' || e.inputType === 'insertLineBreak') before++; });
function tell() { fetch('/told', { method: 'POST', body: JSON.stringify({ text: f.value ?? lines(), enters: enters + before, pastes, focus: document.hasFocus() && document.activeElement === f }) }); }
// A real mail program does a lot of work at every key.
if (%s) f.addEventListener('beforeinput', () => { const end = performance.now() + 20; while (performance.now() < end); });
let first = 0, pastes = [];
f.addEventListener('beforeinput', e => { if (e.inputType === 'deleteContentBackward' && !first) first = performance.now(); });
f.addEventListener('paste', e => pastes.push([Math.round(performance.now() - first), e.clipboardData.getData('text/plain').length]));
f.addEventListener('input', tell); setInterval(() => { f.focus(); tell(); }, 200);
</script>"""

told, page = {}, b""


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(page if self.path == "/test" else b"")

    def do_POST(self):
        told.update(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
        self.send_response(204)
        self.end_headers()

    def log_message(self, *_):
        pass


def wait(done, seconds):
    end = time.time() + seconds
    while time.time() < end and not done():
        time.sleep(0.1)
    return done()


def lines_of(text):
    lines = [line.replace("\u00a0", " ").rstrip() for line in text.replace("\r", "").split("\n")]
    while lines and not lines[-1]:
        lines.pop()
    return lines


def main():
    global page
    probe, browser = (str(pathlib.Path(p).resolve()) for p in sys.argv[1:3])
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    bad = 0
    for name, host, title, field, said, wanted, kind in CASES:
        page = (PAGE % (title, FIELDS[field], str(name.startswith("slow")).lower())).encode()
        told.clear()
        with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as profile:
            shown = subprocess.Popen([browser, f"--user-data-dir={profile}", "--no-first-run", "--no-default-browser-check", "--disable-sync", "--disable-extensions", "--use-mock-keychain",
                                      f"--host-resolver-rules=MAP {host}:80 127.0.0.1:{server.server_port}", "--disable-features=HttpsUpgrades,HttpsFirstBalancedModeAutoEnable", "--new-window", f"http://{host}/test"],
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                wait(lambda: told, 40)
                if sys.platform == "darwin" and not told.get("focus"):
                    subprocess.run(["osascript", "-e", f'tell application "System Events" to set frontmost of (first process whose unix id is {shown.pid}) to true'], capture_output=True)
                if not wait(lambda: told.get("focus"), 20):
                    print(f"BAD {name}: the page did not get the focus: {told}")
                    bad += 1
                    continue
                time.sleep(1.5)
                run = subprocess.run([probe, said] + (["slow" if name.startswith("slow") else "live"] if "while speaking" in name else []), capture_output=True, text=True, encoding="utf-8", timeout=60)
                time.sleep(0.8)
                if name.startswith("slow"):
                    wait(lambda: lines_of(told.get("text", "")) == wanted, 10)
                news = json.loads(run.stderr.strip().splitlines()[-1]) if run.stderr.strip().endswith("}") else {"problem": run.stderr}
                got = lines_of(told.get("text", ""))
                good = got == wanted and told["enters"] == 0 and news.get("clipboard_same") and news.get("kind", "").endswith(kind)
                print(f"{'ok ' if good else 'BAD'} {name}: {got}, Enter pressed {told['enters']} times, pastes [ms since the first Backspace, characters] {told.get('pastes')}, {news}", flush=True)
                bad += not good
            finally:
                shown.terminate()
                try:
                    shown.wait(10)
                except subprocess.TimeoutExpired:
                    shown.kill()
                time.sleep(1)
    return 1 if bad else 0


sys.exit(main())
