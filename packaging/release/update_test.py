#!/usr/bin/env python3
"""A real update between two test versions, and the ways it must not happen. Mac and Windows.

  update_test.py build    makes both versions in build/update-test (Mac: hold the build lock)
  update_test.py run      installs the older one and lets it meet good and bad releases on a server on this computer

The test versions trust a key made for the test and ask only this computer. On a Mac they also have a bundle id, an app
name and a data folder of their own, so the installed BloodFlow is never touched. On Windows they are the real thing: run
it only on a computer without BloodFlow, such as a CI runner.
"""
import base64, glob, hashlib, http.server, json, os, pathlib, plistlib, re, shutil, signal, ssl, subprocess, sys, threading, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import feed

MAC = sys.platform == "darwin"
ROOT = pathlib.Path(__file__).resolve().parents[2]
WORK = ROOT / "build" / "update-test"
TREE = WORK / "tree"
OLD, NEW = "9.1.0", "9.2.0"
PORT = 8471
HOME = pathlib.Path.home()
if MAC:
    BASE = f"http://127.0.0.1:{PORT}"
    NAME = "BloodFlow Update Test"
    APP = pathlib.Path(f"/Applications/{NAME}.app")
    DATA = HOME / "Library/Application Support" / NAME
    LOCK = HOME / "Library/Application Support/app.bloodflow.updatetest"
    PLATFORM, MINIMUM = "macos-arm64", "15.0"
else:
    BASE = f"https://localhost:{PORT}"
    APP = pathlib.Path(os.environ["LOCALAPPDATA"]) / "Programs/BloodFlow"
    DATA = pathlib.Path(os.environ["APPDATA"]) / "BloodFlow"
    PLATFORM, MINIMUM = "windows-x64", "10.0.17763"
    # PowerShell 7 leaves its own modules here, and the older one, started from here, then misses its own.
    os.environ.pop("PSModulePath", None)


def run(*args, **more):
    return subprocess.run([str(a) for a in args], check=True, **more)


def openssl():
    for path in (shutil.which("openssl"), r"C:\Program Files\Git\usr\bin\openssl.exe"):
        if path and os.path.exists(path):
            return path
    sys.exit("openssl is missing")


def make_key(name):
    path = WORK / f"{name}.pem"
    if not path.exists():
        run(openssl(), "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", path)
    der = run(openssl(), "ec", "-in", path, "-pubout", "-outform", "DER", capture_output=True).stdout
    return base64.b64encode(der[-65:]).decode()


def sign(text, key):
    der = subprocess.run([openssl(), "dgst", "-sha256", "-sign", str(WORK / f"{key}.pem")], input=text.encode(), capture_output=True, check=True).stdout
    at, parts = 2, []
    for _ in range(2):
        size = der[at + 1]
        parts.append(int.from_bytes(der[at + 2:at + 2 + size], "big").to_bytes(32, "big"))
        at += 2 + size
    return base64.b64encode(b"".join(parts)).decode()


def change(path, *pairs):
    path = TREE / path
    text = path.read_bytes().decode()
    for old, new in pairs:
        text, n = re.subn(old, lambda _: new, text, count=1)
        assert n, f"{path.name} has no {old}"
    path.write_bytes(text.encode())


def copy_tree():
    if MAC:
        TREE.mkdir(parents=True, exist_ok=True)
        run("rsync", "-a", "--delete", "--exclude", "/build", "--exclude", "/dist", "--exclude", "/.git", "--exclude", "/site", f"{ROOT}/", f"{TREE}/")
        (TREE / "build").mkdir(exist_ok=True)
        if (ROOT / "build/helper").exists():
            run("rsync", "-a", "--exclude", "cmake", f"{ROOT}/build/helper", f"{TREE}/build/")
    else:
        shutil.rmtree(TREE, ignore_errors=True)
        shutil.copytree(ROOT, TREE, ignore=lambda d, _: {"build", "dist", ".git", "site"} if pathlib.Path(d) == ROOT else set())
        # build.ps1 has made the helper just before; it takes ten minutes and is the same in every version.
        helper = "build/helper/bloodflow-clean.exe"
        (TREE / helper).parent.mkdir(parents=True)
        shutil.copy2(ROOT / helper, TREE / helper)
        (TREE / "packaging/windows/helper.ps1").write_text("exit 0\n")


def build():
    WORK.mkdir(parents=True, exist_ok=True)
    key = make_key("good")
    make_key("bad")
    for version in (OLD, NEW):
        copy_tree()
        change("package.blood", (r'version: "[0-9.]+"', f'version: "{version}"'))
        change("src/update/trust.blood", (r'VERSION: str = "[0-9.]+"', f'VERSION: str = "{version}"'),
               (r'FEED: str = "[^"]+"', f'FEED: str = "{BASE}/release.json"'), (r'    "[A-Za-z0-9+/=]{80,}",', f'    "{key}",'))
        # Soon, often, and with the user at the computer.
        change("src/app/updates.blood", (r"FIRST_NS: u64 = [0-9_]+", "FIRST_NS: u64 = 2_000_000_000"), (r"AWAY_MS: u64 = [0-9_]+", "AWAY_MS: u64 = 0"))
        if MAC:
            change("packaging/mac/build.sh", (r"bundle_id=app\.bloodflow", "bundle_id=app.bloodflow.updatetest"))
            change("packaging/mac/Info.plist", (r"<string>app\.bloodflow</string>", "<string>app.bloodflow.updatetest</string>"),
                   (r"<key>CFBundleDisplayName</key>\s*<string>BloodFlow</string>", f"<key>CFBundleDisplayName</key><string>{NAME}</string>"))
            change("src/core/storage.blood", (r'\bFOLDER: str = "BloodFlow"', f'FOLDER: str = "{NAME}"'), (r'OLD_FOLDER: str = "TinyDictate"', 'OLD_FOLDER: str = "BloodFlow Update Test Old"'))
            change("src/mac/native/download.m", (r'address == nil \|\| !\[address\.scheme isEqualToString:@"https"\]', "address == nil"))
            run(TREE / "packaging/mac/build.sh", env={**os.environ, "BLOODFLOW_NO_DMG": "1"})
        else:
            run("powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", TREE / "packaging/windows/build.ps1")
        out = WORK / version
        shutil.rmtree(out, ignore_errors=True)
        shutil.copytree(TREE / "dist", out, symlinks=True)


class Server(http.server.SimpleHTTPRequestHandler):
    body = b""      # release.json
    file = None     # what the update's address gives
    cut = False     # break off half way
    seen = []

    def do_GET(self):
        Server.seen.append((self.path, dict(self.headers)))
        if self.path == "/release.json":
            data, start = Server.body, 0
        else:
            data = Server.file.read_bytes()
            wanted = re.match(r"bytes=(\d+)-", self.headers.get("Range", ""))
            start = int(wanted.group(1)) if wanted else 0
        self.send_response(206 if start else 200)
        self.send_header("Content-Length", str(len(data) - start))
        self.end_headers()
        rest = data[start:]
        try:
            if Server.cut and self.path != "/release.json":
                self.wfile.write(rest[: len(rest) // 2])
                self.close_connection = True
                self.connection.close()
                return
            self.wfile.write(rest)
        except OSError:
            pass

    def log_message(self, *_):
        pass


def serve():
    server = http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Server)
    if not MAC:
        run(openssl(), "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
            "-keyout", WORK / "tls.key", "-out", WORK / "tls.crt", capture_output=True)
        run("certutil", "-addstore", "Root", WORK / "tls.crt", capture_output=True)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(WORK / "tls.crt", WORK / "tls.key")
        server.socket = context.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def update_file(version):
    return WORK / version / (f"BloodFlow-{version}-macos-arm64.zip" if MAC else f"BloodFlow-{version}-setup.exe")


def offer(version, file=None, key="good", served=None):
    """Release data for `version` with `file`; `served` is what the server gives instead."""
    file = file or update_file(NEW)
    text = feed.text(version, "2026-01-01", BASE, [feed.entry(PLATFORM, version, MINIMUM, BASE, file)])
    Server.body, Server.file, Server.cut, Server.seen = feed.seal(text, sign(text, key)).encode(), served or file, False, []


def pids():
    if MAC:
        out = subprocess.run(["pgrep", "-f", f"^{APP}/Contents/MacOS/BloodFlow"], capture_output=True, text=True).stdout
        return [int(p) for p in out.split()]
    out = subprocess.run(["powershell", "-NoProfile", "-Command", "(Get-Process BloodFlow -ErrorAction SilentlyContinue).Id"], capture_output=True, text=True).stdout
    return [int(p) for p in out.split()]


def installed():
    """The version that is there now, and a sum over all its files."""
    files = sorted(p for p in APP.rglob("*") if p.is_file() and not p.name.startswith("unins"))
    total = hashlib.sha256()
    for p in files:
        total.update(str(p.relative_to(APP)).encode() + p.read_bytes())
    if MAC:
        return plistlib.loads((APP / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"], total.hexdigest()
    key = r"HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{7B0C6D0E-3C55-4C0B-9C7A-2F4E6D1B8A53}_is1"
    out = subprocess.run(["powershell", "-NoProfile", "-Command", f"(Get-ItemProperty '{key}').DisplayVersion"], capture_output=True, text=True).stdout
    return out.strip(), total.hexdigest()


def start():
    run("open", APP) if MAC else subprocess.Popen([str(APP / "BloodFlow.exe")])


def stop():
    for pid in pids():
        os.kill(pid, signal.SIGTERM) if MAC else subprocess.run(["taskkill", "/F", "/PID", str(pid)], capture_output=True)
    wait(lambda: not pids(), 20, "the app to end")


def wait(done, seconds, what):
    end = time.time() + seconds
    while time.time() < end:
        if done():
            return
        time.sleep(0.25)
    raise AssertionError(f"waited {seconds} s for {what}\n{log()}\n{Server.seen}")


def log():
    path = DATA / "BloodFlow.log"
    return path.read_text(encoding="utf-8") if path.exists() else ""


def asked(path="/release.json"):
    return any(p == path for p, _ in Server.seen)


def fresh():
    for name in ("BloodFlow.log", "update.json"):
        (DATA / name).unlink(missing_ok=True)
    shutil.rmtree(DATA / "updates", ignore_errors=True)


def refuses(name, evidence, seconds=40):
    """The old version stays, whole and running."""
    before = installed()
    fresh()
    start()
    wait(evidence, seconds, name)
    time.sleep(3)
    assert installed() == before and len(pids()) == 1, f"{name}: {installed()[0]}, running: {pids()}"
    print(f"ok  {name}", flush=True)
    stop()


def put_in(version):
    if MAC:
        shutil.rmtree(APP, ignore_errors=True)
        run("ditto", WORK / version / "BloodFlow.app", APP)
    else:
        run(update_file(version), "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART")


def try_all():
    DATA.mkdir(parents=True, exist_ok=True)
    # Nothing to explain, and no large model to fetch.
    mine = {"version": 2, "setup_done": True, "access_shown": True, "access_asked": True, "sounds": False, "microphone": "my microphone", "language": "uk", "languages": ["uk"]}
    (DATA / "settings.json").write_text(json.dumps(mine), encoding="utf-8")
    put_in(OLD)
    good = update_file(NEW)
    broken = WORK / "broken.bin"
    data = bytearray(good.read_bytes())
    data[len(data) // 2] ^= 1
    broken.write_bytes(data)

    offer(OLD)
    refuses("the same version", asked)
    offer("9.0.9")
    refuses("an older version", asked)
    offer(NEW, key="bad")
    refuses("a bad signature", lambda: "area=Update code=1" in log())
    offer(NEW)
    Server.body = Server.body.replace(NEW.encode(), b"9.3.0")
    refuses("changed release data", lambda: "area=Update code=1" in log())
    offer(NEW, served=broken)
    refuses("a damaged download", lambda: "area=Update code=2" in log())
    offer(NEW)
    Server.cut = True
    refuses("a cut-off download", lambda: any(p != "/release.json" for p, _ in Server.seen))
    server.shutdown(); server.server_close()
    refuses("no server", lambda: "started" in log(), 10)
    globals()["server"] = serve()

    if MAC:
        # Everything about it is right but the certificate.
        other = WORK / "other"
        shutil.rmtree(other, ignore_errors=True)
        run("ditto", WORK / NEW / "BloodFlow.app", other / "BloodFlow.app")
        run("codesign", "--force", "--deep", "--sign", "-", "--identifier", "app.bloodflow.updatetest", other / "BloodFlow.app", capture_output=True)
        strange = other / "BloodFlow.zip"
        run("ditto", "-c", "-k", "--keepParent", other / "BloodFlow.app", strange)
        offer(NEW, strange)
        refuses("another signer", lambda: "area=Update code=2" in log())
    else:
        # A file that cannot be replaced: the installer gives up half way and brings the old version back.
        before = installed()
        offer(NEW)
        fresh()
        held = subprocess.Popen(["powershell", "-NoProfile", "-Command",
                                 f"$f=[IO.File]::Open('{APP / 'models' / 'tinylid.bin'}','Open','Read','Read'); Start-Sleep 600"])
        time.sleep(3)
        start()
        first = []
        wait(lambda: first or first.extend(pids()) or first, 20, "the app to start")
        wait(lambda: pids() and pids() != first and "started" in log() and log().count(" started") >= 2, 180, "the old version to come back")
        held.kill()
        now = installed()
        assert now[1] == before[1], "the old version did not come back whole"
        print("ok  an installation that fails half way", flush=True)
        stop()
        put_in(OLD)

    # And now the real thing. What was cut off is there already, so it goes on from there.
    offer(NEW)
    fresh()
    history = DATA / "BloodFlow.db"
    assert history.exists()
    start()
    wait(lambda: pids(), 20, "the app to start")
    first = pids()
    wait(lambda: log().count(" started") >= 2 and pids() and pids() != first, 180, "the new version to start")
    time.sleep(4)
    version, total = installed()
    assert version == NEW and len(pids()) == 1, (version, pids())
    kept = json.loads((DATA / "settings.json").read_text(encoding="utf-8"))
    assert kept["microphone"] == "my microphone" and kept["language"] == "uk" and not kept["sounds"] and history.exists()
    assert not (DATA / "update.json").exists()
    loads = [h for p, h in Server.seen if p != "/release.json"]
    checks = [h for p, h in Server.seen if p == "/release.json"]
    assert loads and checks and all(h.get("User-Agent") == "BloodFlow" for h in loads + checks), (checks, loads)
    print("    asked with:", {k: v for k, v in checks[0].items()})
    if MAC:
        run("codesign", "--verify", "--deep", "--strict", APP)
        need = [subprocess.run(["codesign", "-d", "-r-", str(a)], capture_output=True).stdout for a in (WORK / OLD / "BloodFlow.app", APP)]
        assert need[0] == need[1] and b"certificate" in need[0]
        left = glob.glob("/private/var/folders/*/*/T/TemporaryItems/*/BloodFlow.app")
        assert not left, left
    print("ok  a newer version: installed and started, settings and history kept", flush=True)
    stop()


def tidy():
    try:
        stop()
    except AssertionError:
        pass
    if MAC:
        for path in (APP, DATA, LOCK):
            shutil.rmtree(path, ignore_errors=True)


if __name__ == "__main__":
    if sys.argv[1:] == ["build"]:
        build()
    elif sys.argv[1:] == ["run"]:
        server = serve()
        try:
            try_all()
        finally:
            tidy()
        print("all good")
    else:
        sys.exit(__doc__)
