import type { Radio, Track } from "./types";

/** Used as a track so that it shares the player. The identifier can't be the one of a file. */
export const asTrack = (r: Radio): Track => ({
  id: -r.id,
  title: r.name,
  artist: r.genre ?? "Radio",
  album: "Radio",
  stream: r.url,
  cover: r.image,
  genre: r.genre,
  ext: null,
  track_no: 0,
  disc_no: 1,
  year: 0,
  artist_id: 0,
  album_id: 0,
  duration_ms: 0,
});

/** Colour of a station, always the same for its name. The apps use the same one. */
export function hue(name: string): number {
  let h = 0;
  for (const c of name) h = (h * 31 + (c.codePointAt(0) ?? 0)) % 100_003;
  return h % 360;
}

/** What people type, as an address: `radio.com/live` is https. */
export function address(text: string): string {
  const t = text.trim();
  return t && !/^[a-z][a-z0-9+.-]*:/i.test(t) ? `https://${t}` : t;
}
