import tailwindcss from "@tailwindcss/vite";
import react from "@vitejs/plugin-react";
import { defineConfig } from "vite";

export default defineConfig({
  plugins: [react(), tailwindcss()],
  // `npm run dev` with the backend running separately.
  // The Host header is kept, because the backend rejects writes from other origins.
  server: { proxy: { "/api": { target: process.env.BACKEND_URL ?? "http://127.0.0.1:8096", changeOrigin: false } } },
  // hls.js is large but only loaded by the video player when it is needed.
  build: { target: "es2022", chunkSizeWarningLimit: 700 },
});
