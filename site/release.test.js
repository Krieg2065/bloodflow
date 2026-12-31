import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { FEED, KEYS, PROJECT } from "./src/config.js";
import { answerInParts } from "./src/part.js";
import { conditions, fetchRelease, readRelease, visitorSystem } from "./src/release.js";

const base64 = (b) => Buffer.from(b).toString("base64");
const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
const key = base64(await crypto.subtle.exportKey("raw", pair.publicKey));
const entry = (platform) => ({ platform, version: "1.2.0", download: { url: "https://example.com/app", bytes: 41_200_000, sha256: "00" } });
async function sealed(platforms, more = {}) {
  const signed = JSON.stringify({ format: 1, product: "BloodFlow", version: "1.2.0", date: "2027-01-01", page: "https://example.com", platforms, ...more });
  return JSON.stringify({ signed, signature: base64(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, pair.privateKey, new TextEncoder().encode(signed))) });
}
const answer = (status, body = "") => async () => new Response(body, { status });

test("the page trusts the same key and address as the apps", () => {
  const app = readFileSync(new URL("../src/update/trust.blood", import.meta.url), "utf8");
  for (const known of KEYS) assert.ok(app.includes(`"${known}"`));
  assert.ok(app.includes(`"${FEED}"`));
  assert.ok(FEED.startsWith(PROJECT));
});

test("a release for both systems", async () => {
  const release = await readRelease(await sealed([entry("macos-arm64"), entry("windows-x64")]), [key]);
  assert.equal(release.mac.size, "42 MB");
  assert.equal(release.windows.version, "1.2.0");
  assert.equal(conditions(release)["no-mac"], false);
});

test("a release for one system leaves the other as coming soon", async () => {
  const now = conditions(await readRelease(await sealed([entry("macos-arm64")]), [key]));
  assert.deepEqual([now.mac, now.windows, now["no-windows"], now.out], [true, false, true, true]);
});

test("no release yet is not an error, everything else is unknown", async () => {
  const quiet = console.error;
  console.error = () => {};
  assert.equal((await fetchRelease("x", [key], answer(404))).state, "none");
  assert.equal((await fetchRelease("x", [key], answer(500))).state, "unknown");
  assert.equal((await fetchRelease("x", [key], answer(200, "<html>"))).state, "unknown");
  assert.equal((await fetchRelease("x", KEYS, answer(200, await sealed([entry("macos-arm64")])))).state, "unknown", "signed by a stranger");
  const changed = (await sealed([entry("macos-arm64")])).replace("example.com/app", "example.org/app");
  assert.equal((await fetchRelease("x", [key], answer(200, changed))).state, "unknown", "changed after signing");
  assert.equal((await fetchRelease("x", [key], async () => { throw new Error("no network"); })).state, "unknown");
  console.error = quiet;
});

test("the visitor's system", () => {
  assert.equal(visitorSystem("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)"), "mac");
  assert.equal(visitorSystem("Mozilla/5.0 (Windows NT 10.0; Win64; x64)"), "windows");
  assert.equal(visitorSystem("Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X)"), "other");
  assert.equal(visitorSystem("Mozilla/5.0 (Linux; Android 16)"), "other");
});

test("the video comes in the parts a browser asks for", async () => {
  const ask = async (range) => {
    const request = new Request("https://example.com/launch.mp4", { headers: range ? { Range: range } : {} });
    const got = await answerInParts(request, new Response("0123456789", { headers: { "Content-Type": "video/mp4" } }));
    return [got.status, got.headers.get("Content-Range"), await got.text()];
  };
  assert.deepEqual(await ask("bytes=0-1"), [206, "bytes 0-1/10", "01"]);
  assert.deepEqual(await ask("bytes=7-"), [206, "bytes 7-9/10", "789"]);
  assert.deepEqual(await ask("bytes=-3"), [206, "bytes 7-9/10", "789"]);
  assert.deepEqual(await ask("bytes=5-99"), [206, "bytes 5-9/10", "56789"]);
  assert.deepEqual(await ask("bytes=10-"), [416, "bytes */10", ""]);
  assert.deepEqual(await ask(), [200, null, "0123456789"]);
});
