import { bindings, defineConfig } from "cf/config";
import * as entrypoint from "./src/worker.js" with { type: "cf-worker" };

// The page is reached through the Pages project `bloodflow-app` (see pages/), because an address on workers.dev names
// the account.
export default defineConfig({
  worker: {
    name: "bloodflow-site",
    entrypoint,
    compatibilityDate: "2026-12-01",
    workersDev: false,
    previewUrls: false,
    // Static files are served without it.
    assets: { runWorkerFirst: ["/", "/launch.mp4"], notFoundHandling: "404-page" },
    env: {
      ASSETS: bindings.assets(),
      // Only for trying the page against release data of your own.
      ...(process.env.TEST_FEED ? { FEED: bindings.text(process.env.TEST_FEED), KEYS: bindings.text(process.env.TEST_KEY ?? "") } : {}),
    },
  },
});
