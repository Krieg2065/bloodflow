// Cloudflare's file server ignores the Range header, and Safari plays no video without it.

/** The first and last byte that `Range: bytes=...` asks for, null for the whole file, or false when it is outside. */
export function wantedPart(header, size) {
  const [, from, to] = /^bytes=(\d*)-(\d*)$/.exec(header ?? "") ?? [];
  if (!from && !to) return null;
  const first = from ? Number(from) : Math.max(0, size - Number(to));
  const last = from && to ? Math.min(Number(to), size - 1) : size - 1;
  return first <= last ? [first, last] : false;
}

export async function answerInParts(request, file) {
  if (!file.ok || !file.body || request.method !== "GET") return file;
  const headers = new Headers(file.headers);
  headers.set("Accept-Ranges", "bytes");
  if (!request.headers.has("Range")) return new Response(file.body, { headers });
  const data = await file.arrayBuffer();
  const part = wantedPart(request.headers.get("Range"), data.byteLength);
  if (part === null) return new Response(data, { headers });
  if (!part) return new Response(null, { status: 416, headers: { "Content-Range": `bytes */${data.byteLength}` } });
  headers.set("Content-Range", `bytes ${part[0]}-${part[1]}/${data.byteLength}`);
  headers.delete("Content-Length");
  return new Response(data.slice(part[0], part[1] + 1), { status: 206, headers });
}
