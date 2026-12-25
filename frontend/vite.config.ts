import tailwindcss from "@tailwindcss/vite";
import react from "@vitejs/plugin-react";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { brotliCompressSync, gzipSync } from "node:zlib";
import { defineConfig, type Plugin } from "vite";

/** Leaves the compressed versions next to the files, so that the server doesn't make them in every visit. */
function precompress(): Plugin {
  return {
    name: "precompress",
    apply: "build",
    // From the files on disk: Vite still changes the code after giving it to the plugins.
    writeBundle({ dir }, bundle) {
      for (const name of Object.keys(bundle)) {
        if (!dir || !/\.(js|css)$/.test(name)) continue;
        const path = join(dir, name);
        const source = readFileSync(path);
        if (source.length < 1024) continue;
        writeFileSync(`${path}.br`, brotliCompressSync(source));
        writeFileSync(`${path}.gz`, gzipSync(source, { level: 9 }));
      }
    },
  };
}

/** The browser asks for the font at once, instead of when it has read the styles. */
function preloadFont(): Plugin {
  return {
    name: "preload-font",
    apply: "build",
    transformIndexHtml: {
      order: "post",
      handler(_, { bundle }) {
        const font = Object.keys(bundle ?? {}).find((n) => /inter-latin-opsz-normal.*\.woff2$/.test(n));
        if (!font) return;
        const attrs = { rel: "preload", as: "font", type: "font/woff2", href: `/${font}`, crossorigin: true };
        return [{ tag: "link", attrs, injectTo: "head" }];
      },
    },
  };
}

export default defineConfig({
  plugins: [react(), tailwindcss(), preloadFont(), precompress()],
  // `npm run dev` with the backend running separately.
  // The Host header is kept, because the backend rejects writes from other origins.
  server: { proxy: { "/api": { target: process.env.BACKEND_URL ?? "http://127.0.0.1:8096", changeOrigin: false } } },
  build: {
    target: "es2022",
    // hls.js is large but only loaded by the video player when it is needed.
    chunkSizeWarningLimit: 700,
    // The libraries change less than the application, and stay in the browser's cache when it is updated.
    rollupOptions: {
      output: {
        manualChunks(id) {
          if (/node_modules\/(react|react-dom|react-router|scheduler|lucide-react|@tanstack\/(react-)?query(-core)?|zustand)\//.test(id)) return "vendor";
        },
      },
    },
  },
});
