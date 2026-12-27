import { createRequire } from "node:module";
import { expect, test } from "vitest";
const candidates = createRequire(import.meta.url)("../launcher/address.js") as (text: string) => string[];

test("numbers and names of the home network use the port of the server", () => {
  expect(candidates("192.168.1.20")[0]).toBe("http://192.168.1.20:8096");
  expect(candidates("nas.local")[0]).toBe("http://nas.local:8096");
  expect(candidates("nas")[0]).toBe("http://nas:8096");
});
test("what was written wins", () => {
  expect(candidates("192.168.1.20:9000")[0]).toBe("http://192.168.1.20:9000");
  expect(candidates(" https://media.example.com/ ")).toEqual(["https://media.example.com"]);
  expect(candidates("http://nas:8096/tv/")).toEqual(["http://nas:8096"]);
});
test("a domain is tried with https first", () => expect(candidates("media.example.com")[0]).toBe("https://media.example.com"));
test("nonsense isn't tried", () => {
  expect(candidates("  ")).toEqual([]);
  expect(candidates("my server")).toEqual([]);
});
