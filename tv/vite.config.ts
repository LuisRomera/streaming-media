import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { brotliCompressSync, gzipSync } from "node:zlib";
import type { Plugin } from "vite";
import { defineConfig } from "vitest/config";
import solid from "vite-plugin-solid";

/** Leaves the compressed versions next to the files, as in the web application. */
function precompress(): Plugin {
  return {
    name: "precompress",
    apply: "build",
    writeBundle({ dir }, bundle) {
      for (const name of Object.keys(bundle)) {
        if (!dir || !/\.(js|css)$/.test(name)) continue;
        const source = readFileSync(join(dir, name));
        if (source.length < 1024) continue;
        writeFileSync(join(dir, `${name}.br`), brotliCompressSync(source));
        writeFileSync(join(dir, `${name}.gz`), gzipSync(source, { level: 9 }));
      }
    },
  };
}

export default defineConfig({
  base: "/tv/",
  plugins: [process.env.VITEST ? [] : solid(), precompress()],
  test: { environment: "node" },
  server: { proxy: { "/api": { target: process.env.BACKEND_URL ?? "http://127.0.0.1:8096", changeOrigin: false } } },
  build: {
    // The server gives it at /tv. Build the web application first: it empties the folder.
    outDir: "../frontend/dist/tv",
    emptyOutDir: true,
    // webOS 5 (2020) has Chrome 68, and Tizen 5.5 (2020) has Chrome 69.
    target: "chrome68",
    cssTarget: "chrome68",
    modulePreload: false,
    chunkSizeWarningLimit: 700,
  },
});
