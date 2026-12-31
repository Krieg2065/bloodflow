import { cloudflare } from "@cloudflare/vite-plugin";
import { defineConfig } from "vite";
import { PROJECT } from "./src/config.js";

export default defineConfig({
  plugins: [
    cloudflare(),
    { name: "project-address", transformIndexHtml: { order: "pre", handler: (html) => html.replaceAll("%PROJECT%", PROJECT) } },
  ],
  environments: { client: { build: { assetsInlineLimit: 0, rollupOptions: { input: { index: "index.html", 404: "404.html" } } } } },
});
