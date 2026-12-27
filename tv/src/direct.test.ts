import { expect, test } from "vitest";
import type { MediaStream, Playback } from "../../frontend/src/lib/types";
import { playsDirectly } from "./direct";

const stream = (kind: string, codec: string) => ({ index: 0, kind, codec }) as MediaStream;
const file = (name: string, video: string) => ({ name, mime: "", video: stream("video", video) }) as Playback;
const never = { canPlayType: () => "" as const };
const always = { canPlayType: () => "probably" as const };

test("what the browser says it plays, plays", () => {
  expect(playsDirectly(file("a.mp4", "h264"), undefined, always, false)).toBe(true);
});
test("a TV plays Matroska files and Dolby sound that its browser denies", () => {
  expect(playsDirectly(file("a.mkv", "hevc"), stream("audio", "eac3"), never, true)).toBe(true);
  expect(playsDirectly(file("a.mkv", "hevc"), stream("audio", "eac3"), never, false)).toBe(false);
});
test("sound that TVs have no decoder for is converted, instead of playing in silence", () => {
  expect(playsDirectly(file("a.mkv", "h264"), stream("audio", "dts"), never, true)).toBe(false);
  expect(playsDirectly(file("a.mkv", "h264"), stream("audio", "truehd"), never, true)).toBe(false);
});
test("unknown files are converted", () => {
  expect(playsDirectly(file("a.wmv", "wmv3"), undefined, never, true)).toBe(false);
});
