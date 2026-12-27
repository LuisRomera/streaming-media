// Makes the packages for the TVs: `npm run package`, or `npm run package -- --tizen-profile NAME` to sign the one of Samsung.
import { execFileSync } from "node:child_process";
import { cpSync, mkdirSync, readFileSync, rmSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const out = join(root, "dist");
const { version } = JSON.parse(readFileSync(join(root, "package.json"), "utf8"));
const run = (cmd, args, cwd = root) => execFileSync(cmd, args, { cwd, stdio: "inherit" });
const at = process.argv.indexOf("--tizen-profile");
const profile = at > 0 ? process.argv[at + 1] : null;

for (const [name, file, pattern] of [["webos", "appinfo.json", /"version": "([^"]+)"/], ["tizen", "config.xml", /tv" version="([^"]+)"/]]) {
  const found = readFileSync(join(root, name, file), "utf8").match(pattern)?.[1];
  if (found !== version) throw new Error(`${name}/${file} says ${found}, and package.json ${version}`);
}
rmSync(out, { recursive: true, force: true });
for (const name of ["webos", "tizen"]) {
  mkdirSync(join(out, name), { recursive: true });
  for (const from of ["launcher", name]) cpSync(join(root, from), join(out, name), { recursive: true, filter: (f) => !f.endsWith("package.json") });
}

const ares = join(dirname(createRequire(import.meta.url).resolve("@webos-tools/cli/package.json")), "bin", "ares-package.js");
run(process.execPath, [ares, "--no-minify", join(out, "webos"), "-o", out]);

if (profile) run("tizen", ["package", "-t", "wgt", "-s", profile, "-o", out, "--", join(out, "tizen")]);
else {
  run("zip", ["-qrX", join(out, `StreamingMedia_${version}_unsigned.wgt`), "."], join(out, "tizen"));
  console.log("The package for Samsung isn't signed: TVs only install it after signing it with your certificate (see README.md).");
}
