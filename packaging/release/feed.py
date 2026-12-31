#!/usr/bin/env python3
"""Makes release.json, the file the apps and the website read. docs/releasing.md describes it.

  feed.py entry PLATFORM VERSION MINIMUM BASE_URL DOWNLOAD [UPDATE]   one system's entry, from its files
  feed.py old FEED PLATFORM                                           the entry of an earlier release
  feed.py text VERSION DATE PAGE ENTRY...                             the text to sign
  feed.py seal TEXT SIGNATURE                                         release.json
"""
import hashlib, json, os, sys


def about(path, base):
    with open(path, "rb") as f:
        data = f.read()
    name = os.path.basename(path)
    return {"name": name, "url": f"{base}/{name}", "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}


def entry(platform, version, minimum, base, download, update=None):
    return {"platform": platform, "version": version, "minimum": minimum,
            "download": about(download, base), "update": about(update or download, base)}


def text(version, date, page, entries):
    feed = {"format": 1, "product": "BloodFlow", "channel": "alpha", "version": version, "date": date, "page": page, "platforms": entries}
    return json.dumps(feed, separators=(",", ":"))


def seal(signed, signature):
    return json.dumps({"signed": signed, "signature": signature}, indent=1) + "\n"


if __name__ == "__main__":
    what, *rest = sys.argv[1:] or [""]
    if what == "entry":
        print(json.dumps(entry(*rest)))
    elif what == "old":
        inner = json.loads(json.load(open(rest[0]))["signed"])
        print(json.dumps(next(e for e in inner["platforms"] if e["platform"] == rest[1])))
    elif what == "text":
        sys.stdout.write(text(*rest[:3], [json.loads(e) for e in rest[3:]]))
    elif what == "seal":
        sys.stdout.write(seal(*rest))
    else:
        sys.exit(__doc__)
