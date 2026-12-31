// Reads the signed release data, the same file the apps read.

const bytes = (base64) => Uint8Array.from(atob(base64), (c) => c.charCodeAt(0));

/** What the page needs to know: `{ state: "out" | "none" | "unknown", version, date, page, mac, windows }`. */
export async function readRelease(body, keys) {
  const { signed, signature } = JSON.parse(body);
  let good = false;
  for (const key of keys) {
    const trusted = await crypto.subtle.importKey("raw", bytes(key), { name: "ECDSA", namedCurve: "P-256" }, false, ["verify"]);
    good ||= await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, trusted, bytes(signature), new TextEncoder().encode(signed));
  }
  if (!good) throw new Error("the release data is not signed");
  const feed = JSON.parse(signed);
  if (feed.format !== 1 || feed.product !== "BloodFlow") throw new Error("not BloodFlow's release data");
  const one = (platform) => {
    const entry = feed.platforms.find((p) => p.platform === platform);
    if (!entry || !entry.download.url.startsWith("https://")) return null;
    return { version: entry.version, url: entry.download.url, size: `${Math.ceil(entry.download.bytes / 1e6)} MB`, sha256: entry.download.sha256 };
  };
  const mac = one("macos-arm64");
  const windows = one("windows-x64");
  return { state: mac || windows ? "out" : "none", version: feed.version, date: feed.date, page: feed.page, mac, windows };
}

export async function fetchRelease(feed, keys, get = fetch) {
  try {
    const answer = await get(feed, { headers: { "User-Agent": "BloodFlow" }, cf: { cacheTtlByStatus: { "200-299": 60, 404: 20, "500-599": 0 }, cacheEverything: true } });
    if (answer.status === 404) return { state: "none", mac: null, windows: null };
    if (!answer.ok) throw new Error(`status ${answer.status}`);
    return await readRelease(await answer.text(), keys);
  } catch (error) {
    console.error("release data:", error.message);
    return { state: "unknown", mac: null, windows: null };
  }
}

/** "mac", "windows", or "other" for phones and everything else. */
export function visitorSystem(agent) {
  if (/iPhone|iPad|Android|Mobile/i.test(agent)) return "other";
  if (/Windows NT/i.test(agent)) return "windows";
  if (/Macintosh|Mac OS X/i.test(agent)) return "mac";
  return "other";
}

/** The names that `data-if` in index.html may use, and whether each is true. */
export function conditions(release) {
  const known = release.state !== "unknown";
  return {
    mac: !!release.mac, windows: !!release.windows, out: release.state === "out", none: release.state === "none", unknown: !known,
    "no-mac": known && !release.mac, "no-windows": known && !release.windows, "only-one": release.state === "out" && !(release.mac && release.windows),
  };
}
