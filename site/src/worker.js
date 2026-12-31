// Fills the newest release into the page. Everything else is a plain file.
import { FEED, KEYS } from "./config.js";
import { answerInParts } from "./part.js";
import { conditions, fetchRelease, visitorSystem } from "./release.js";

const HEADERS = {
  "Content-Type": "text/html; charset=utf-8",
  // It depends on the visitor's system and on the newest release.
  "Cache-Control": "private, no-cache",
  "Content-Security-Policy": "default-src 'none'; style-src 'self'; script-src 'self'; font-src 'self'; img-src 'self'; media-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  "Referrer-Policy": "no-referrer",
  "X-Content-Type-Options": "nosniff",
};

export default {
  async fetch(request, env) {
    if (new URL(request.url).pathname === "/launch.mp4") {
      const whole = new Request(request);
      whole.headers.delete("Range");
      return answerInParts(request, await env.ASSETS.fetch(whole));
    }
    const [page, release] = await Promise.all([env.ASSETS.fetch(request), fetchRelease(env.FEED ?? FEED, env.KEYS ? [env.KEYS] : KEYS)]);
    if (!page.ok || !page.body) return page;
    const true_now = conditions(release);
    const value = (path) => path.split(".").reduce((v, k) => v?.[k], release) ?? "";
    const filled = new HTMLRewriter()
      .on("html", { element: (e) => e.setAttribute("data-system", visitorSystem(request.headers.get("User-Agent") ?? "")) })
      .on("[data-if]", {
        element(e) {
          if (true_now[e.getAttribute("data-if")]) e.removeAttribute("data-if");
          else e.remove();
        },
      })
      .on("[data-text]", { element: (e) => { e.setInnerContent(value(e.getAttribute("data-text"))); } })
      .on("a[data-href]", { element: (e) => { const to = value(e.getAttribute("data-href")); if (to) e.setAttribute("href", to); } })
      .transform(page);
    return new Response(filled.body, { headers: HEADERS });
  },
};
