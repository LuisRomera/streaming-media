import { describe, expect, it } from "vitest";
import { address, asTrack, hue } from "./radio";

describe("radio", () => {
  it("never shares its identifier with a file", () => {
    const t = asTrack({ id: 3, name: "RockFM", url: "https://a/b.mp3", genre: null });
    expect([t.id, t.stream, t.artist, t.duration_ms]).toEqual([-3, "https://a/b.mp3", "Radio", 0]);
  });
  it("gives each name its colour", () => {
    // The apps check the same ones.
    expect([hue("RockFM"), hue("Radiolé"), hue("")]).toEqual([286, 128, 0]);
    expect(hue("LOS40")).not.toBe(hue("LOS40 Classic"));
  });
  it("completes addresses", () => {
    expect(address(" radio.com/live ")).toBe("https://radio.com/live");
    expect(address("http://radio.com")).toBe("http://radio.com");
    expect(address(" ")).toBe("");
  });
});
