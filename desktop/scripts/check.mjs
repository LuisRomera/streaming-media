// Uses a real server of this system from beginning to end: libraries, streaming, files with
// spaces and accents, uploads, trash. What the tests of `backend/` can't see is whether paths,
// disks and ffmpeg behave the same on Windows.
//
//   node scripts/check.mjs PROGRAM [FOLDER WITH FFMPEG]
import { spawn, spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const [program, programs] = process.argv.slice(2);
if (!program) throw new Error("Which server?");
const exe = process.platform === "win32" ? ".exe" : "";
const tool = (name) => {
  const own = programs && path.resolve(programs, `streaming-${name}${exe}`);
  return own && fs.existsSync(own) ? own : name;
};
const here = path.dirname(fileURLToPath(import.meta.url));
// With the real name: Windows gives a short one, and macOS a link.
const base = fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), "streaming-media-")));
const media = path.join(base, "Médiá and more");
const [films, photos, inbox] = ["Films", "Photos", "Inbox"].map((n) => path.join(media, n));
for (const d of [films, photos, inbox, path.join(films, "Amélie (2001)")]) fs.mkdirSync(d, { recursive: true });

function ffmpeg(...args) {
  const r = spawnSync(tool("ffmpeg"), ["-v", "error", "-nostdin", "-y", ...args], { encoding: "utf8" });
  if (r.status !== 0) throw new Error(`ffmpeg: ${r.error ?? r.stderr}`);
}
const film = path.join(films, "Amélie (2001)", "Amélie (2001).mkv");
ffmpeg("-f", "lavfi", "-i", "testsrc=s=640x360:r=24:d=60", "-f", "lavfi", "-i", "sine=d=60",
  "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-g", "48", "-c:a", "aac", film);
ffmpeg("-f", "lavfi", "-i", "testsrc=s=320x240", "-frames:v", "1", path.join(photos, "Año nuevo.jpg"));

const port = 8900 + Math.floor(Math.random() * 90);
const server = spawn(path.resolve(program), {
  cwd: base,
  stdio: ["ignore", "inherit", "inherit"],
  env: {
    ...process.env, DATABASE_URL: "", MEDIA_ROOTS: media, DATA_DIR: path.join(base, "data"), BIND_ADDR: `127.0.0.1:${port}`,
    STATIC_DIR: path.resolve(here, "../../frontend/dist"), FFMPEG_PATH: tool("ffmpeg"), FFPROBE_PATH: tool("ffprobe"),
    AUTH_PASSWORD: "check", MUSIC_METADATA: "false", RUST_LOG: "warn",
  },
});

let cookie = "";
let checks = 0;
const url = (p) => `http://127.0.0.1:${port}/api${p}`;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function call(method, p, body, type = "application/json") {
  const raw = body instanceof Uint8Array;
  const r = await fetch(url(p), {
    method, headers: { cookie, ...(body && { "content-type": type }) },
    body: body && (raw ? body : JSON.stringify(body)),
  });
  if (!r.ok) throw new Error(`${method} ${p}: ${r.status} ${await r.text()}`);
  return r.headers.get("content-type")?.includes("json") ? r.json() : r;
}
const get = (p) => call("GET", p);
function check(what, ok, seen) {
  if (!ok) throw new Error(`${what}: ${JSON.stringify(seen)}`);
  checks++;
  console.log(`✓ ${what}`);
}
/** Repeats until it is true. */
async function until(what, test, seconds = 20) {
  let seen;
  for (let i = 0; i < seconds * 5; i++) {
    seen = await test().catch((e) => String(e));
    if (seen && typeof seen !== "string") return check(what, true);
    await sleep(200);
  }
  check(what, false, seen);
}
const slashes = (p) => p.replaceAll("\\", "/");
const list = async (dir) => (await get(`/fs/list?path=${encodeURIComponent(slashes(dir))}`)).entries.map((e) => e.name);

try {
  await until("the server starts", async () => (await fetch(url("/health"))).ok);
  const login = await fetch(url("/auth/login"), {
    method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ password: "check" }),
  });
  cookie = login.headers.get("set-cookie").split(";")[0];

  const [root] = await get("/fs/roots");
  check("paths have only /", root.path === slashes(media), root.path);
  check("knows the disk and that it can write", root.writable && root.free > 0 && root.total >= root.free, root);

  for (const [name, kind, dir] of [["Films", "movies", films], ["Photos", "photos", photos]])
    await call("POST", "/libraries", { name, kind, folders: [slashes(dir)], watch: true });
  await until("finds the film", async () => (await get("/titles?category=movies")).items.length === 1);
  const [title] = (await get("/titles?category=movies")).items;
  const { files } = await get(`/titles/${title.id}`);
  const file = files[0].id;
  check("reads its name and year", title.title === "Amélie" && title.year === 2001, title);
  await until("ffprobe reads it", async () => Math.abs((await get(`/files/${file}/playback`)).duration_ms - 60_000) < 1500);
  await until("ffmpeg makes its image", async () => (await get(`/files/${file}/thumb/md`)).ok);

  const part = await fetch(url(`/files/${file}/stream`), { headers: { cookie, range: "bytes=0-3" } });
  const start = new Uint8Array(await part.arrayBuffer());
  check("plays the original", part.status === 206 && start[0] === 0x1a && start[1] === 0x45, part.status);
  const hls = await call("POST", `/files/${file}/hls`, { start: 0, height: 144 });
  await until("converts it", async () => (await (await fetch(new URL(hls.url, url("/")), { headers: { cookie } })).text()).includes("seg00001.ts"));
  // It stops the conversion while it is far ahead, and here it has to go on.
  await until("finishes the conversion", async () => {
    const text = await (await fetch(new URL(hls.url, url("/")), { headers: { cookie } })).text();
    const last = text.match(/seg\d+\.ts/g).at(-1);
    await fetch(new URL(hls.url.replace("index.m3u8", last), url("/")), { headers: { cookie } });
    return text.includes("ENDLIST");
  }, 40);
  await call("DELETE", hls.url.replace("/api", "").replace("/index.m3u8", ""));

  const data = new Uint8Array(3_000_000).fill(7);
  const upload = await call("POST", "/fs/uploads", { dir: slashes(inbox), name: "New folder/Sub/ñ.bin", size: data.length });
  await call("PUT", `/fs/uploads/${upload.id}?offset=0`, data, "application/octet-stream");
  await until("uploads into new folders", async () => (await list(path.join(inbox, "New folder", "Sub"))).includes("ñ.bin"));
  await call("POST", "/fs/rename", { path: slashes(path.join(inbox, "New folder", "Sub", "ñ.bin")), name: "o.bin" });
  check("renames", (await list(path.join(inbox, "New folder", "Sub")))[0] === "o.bin");
  await call("POST", "/fs/transfer", { move: true, paths: [slashes(path.join(inbox, "New folder", "Sub"))], dest: slashes(inbox) });
  await until("moves a folder", async () => (await list(path.join(inbox, "Sub")))[0] === "o.bin");
  check("the bytes are the same", fs.readFileSync(path.join(inbox, "Sub", "o.bin")).equals(data));
  for (const bad of [slashes(base), `${slashes(media)}/../data`, slashes(path.join(base, "data", "password"))]) {
    const r = await fetch(url(`/fs/list?path=${encodeURIComponent(bad)}`), { headers: { cookie } });
    check(`nothing outside the folders: ${r.status}`, r.status === 403, bad);
  }

  const some = async () => JSON.stringify(await get("/photos/ids")) !== JSON.stringify([]) && (await list(photos)).length;
  await until("finds the photo", some);
  fs.copyFileSync(path.join(photos, "Año nuevo.jpg"), path.join(photos, "Second.jpg"));
  await until("notices new files by itself", async () => (await get(`/fs/list?path=${encodeURIComponent(slashes(photos))}`)).entries.length === 2 && (await get("/system")).counts.photos === 2, 40);
  await call("POST", "/fs/delete", { paths: [slashes(path.join(photos, "Second.jpg"))] });
  await until("deletes to the trash", async () => !fs.existsSync(path.join(photos, "Second.jpg")) && (await get("/trash")).items.length === 1);
  const [gone] = (await get("/trash")).items;
  const back = await call("POST", "/trash/restore", { ids: [gone.id] });
  check("and brings it back", back.restored[0] === slashes(path.join(photos, "Second.jpg")) && fs.existsSync(path.join(photos, "Second.jpg")), back);
  await until("with its place in the library", async () => (await get("/system")).counts.photos === 2);
  console.log(`${checks} checks passed`);
} catch (e) {
  console.error(`✗ ${e.message}`);
  process.exitCode = 1;
} finally {
  server.kill();
  await new Promise((r) => (server.exitCode === null && server.signalCode === null ? server.once("exit", r) : r()));
  fs.rmSync(base, { recursive: true, force: true, maxRetries: 10, retryDelay: 300 });
}
