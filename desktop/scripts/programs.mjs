// Downloads the ffmpeg that goes inside the installers, and checks that it is the expected one.
//
//   node scripts/programs.mjs [TARGET...]     without targets, for this computer
import { createHash } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { gunzipSync } from "node:zlib";

const RELEASE = "https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1";
// SHA-256 of the compressed files.
const PROGRAMS = {
  "aarch64-apple-darwin": ["darwin-arm64", "8923876afa8db5585022d7860ec7e589af192f441c56793971276d450ed3bbfa", "d986a8ec7b030899fe66a8a288ed809a3543338705a3ce178cfb85869c5d80be"],
  "x86_64-apple-darwin": ["darwin-x64", "929b375c1182d956c51f7ac25e0b2b0411fb01f6f407aa15c9758efeb4242106", "d4da574d6e2e197bd259b47d69cf262df9e312af24ad960444f6d806d3d4c186"],
  "x86_64-unknown-linux-gnu": ["linux-x64", "bfe8a8fc511530457b528c48d77b5737527b504a3797a9bc4866aeca69c2dffa", "25d9b6ccb05e3d9de9e04e31e2506d8dd7f9f0418981965ac6df12e8d3afd067"],
  "aarch64-unknown-linux-gnu": ["linux-arm64", "754a678672298bc68156adff58aa7385a592c2b30b1d0ae8750c45c915c4bac0", "2ab6aba60ee84412dff9188720703376cb4e7aaf7e0b5e43aa8249f2acae5bf8"],
  "x86_64-pc-windows-msvc": ["win32-x64", "8883a3dffbd0a16cf4ef95206ea05283f78908dbfb118f73c83f4951dcc06d77", "f309e6223ad89d2fe54bccd420a7709b66fd27540674e92309578ed491a43c8d"],
};
PROGRAMS["x86_64-pc-windows-gnu"] = PROGRAMS["x86_64-pc-windows-msvc"];

const cpu = process.arch === "arm64" ? "aarch64" : "x86_64";
const own = { darwin: `${cpu}-apple-darwin`, linux: `${cpu}-unknown-linux-gnu`, win32: "x86_64-pc-windows-msvc" }[process.platform];
const bin = path.join(path.dirname(fileURLToPath(import.meta.url)), "../bin");
const asked = process.argv.slice(2);
fs.mkdirSync(bin, { recursive: true });

for (const target of asked.length ? asked : [own]) {
  const known = PROGRAMS[target];
  if (!known) throw new Error(`There is no ffmpeg for ${target}`);
  const [name, ...sums] = known;
  await Promise.all(
    ["ffmpeg", "ffprobe"].map(async (program, i) => {
      const file = path.join(bin, `streaming-${program}-${target}${target.includes("windows") ? ".exe" : ""}`);
      if (fs.existsSync(file)) return;
      const answer = await fetch(`${RELEASE}/${program}-${name}.gz`);
      if (!answer.ok) throw new Error(`${program}: ${answer.status}`);
      const packed = Buffer.from(await answer.arrayBuffer());
      const sum = createHash("sha256").update(packed).digest("hex");
      if (sum !== sums[i]) throw new Error(`${program} for ${target} isn't the expected one: ${sum}`);
      fs.writeFileSync(`${file}.part`, gunzipSync(packed), { mode: 0o755 });
      fs.renameSync(`${file}.part`, file);
      console.log(file);
    }),
  );
}
