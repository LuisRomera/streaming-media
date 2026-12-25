import { create } from "zustand";
import { api, artwork, queryClient } from "./api";
import type { Track } from "./types";
import { toast } from "./ui";

export type Repeat = "off" | "all" | "one";

interface Music {
  queue: Track[];
  index: number;
  playing: boolean;
  time: number;
  duration: number;
  volume: number;
  muted: boolean;
  repeat: Repeat;
  shuffled: boolean;
  /** Order before shuffling. */
  original: Track[];
}

const STORE = "music";
const saved = (() => {
  try {
    return JSON.parse(localStorage.getItem(STORE) ?? "{}") as Partial<Music>;
  } catch {
    return {};
  }
})();

export const useMusic = create<Music>(() => ({
  queue: saved.queue ?? [],
  index: saved.index ?? 0,
  playing: false,
  time: 0,
  duration: 0,
  volume: saved.volume ?? 1,
  muted: false,
  repeat: saved.repeat ?? "off",
  shuffled: false,
  original: [],
}));

const audio = new Audio();
audio.preload = "auto";
audio.volume = useMusic.getState().volume;
/** Keeps the next track in the browser cache for a quick change. */
const upcoming = new Audio();
upcoming.preload = "auto";
upcoming.muted = true;

const MIME: Record<string, string> = {
  mp3: "audio/mpeg",
  flac: "audio/flac",
  m4a: "audio/mp4",
  m4b: "audio/mp4",
  aac: "audio/aac",
  ogg: "audio/ogg",
  oga: "audio/ogg",
  opus: "audio/ogg; codecs=opus",
  wav: "audio/wav",
};
/** Tracks whose original file this browser failed to decode (e.g. ALAC in .m4a). */
const undecodable = new Set<number>();

function url(t: Track): string {
  if (t.stream) return t.stream;
  const native = t.ext && MIME[t.ext] && audio.canPlayType(MIME[t.ext]) !== "" && !undecodable.has(t.id);
  return `/api/files/${t.id}/stream${native ? "" : "?compatible=true"}`;
}

const get = useMusic.getState;
const set = useMusic.setState;
let failures = 0;

export const currentTrack = (s: Music): Track | undefined => s.queue[s.index];

/** Stops receiving a station, which goes on without us: playing it again joins it where it is by then. */
function disconnect() {
  audio.pause();
  audio.removeAttribute("src");
  audio.load();
  set({ playing: false, time: 0 });
}

/** Seconds of the current track that have been heard, skipping what was jumped over. */
let heard = 0;
let position = 0;
let counted = false;
const restart = () => {
  heard = position = 0;
  counted = false;
};
/** A track counts after 20 seconds, or half of it if it is shorter, as in the apps. */
function listen() {
  const step = audio.currentTime - position;
  position = audio.currentTime;
  if (step > 0 && step < 2 * audio.playbackRate) heard += step;
  const track = currentTrack(get());
  const length = Number.isFinite(audio.duration) ? audio.duration : get().duration;
  if (!track || counted || !length || heard < Math.min(length / 2, 20)) return;
  counted = true;
  const at = new Date().toISOString();
  void api
    .post("/music/plays", { plays: [{ id: track.id, at }] })
    .then(() => queryClient.invalidateQueries({ queryKey: ["music-history"] }))
    // Older servers don't keep them, and losing one isn't worth a message.
    .catch(() => undefined);
}

function load(play: boolean) {
  restart();
  const track = currentTrack(get());
  if (!track) {
    audio.removeAttribute("src");
    audio.load();
    set({ playing: false, time: 0, duration: 0 });
    return;
  }
  audio.src = url(track);
  set({ time: 0, duration: track.duration_ms / 1000 });
  if (play) void audio.play().catch(() => undefined);
  if ("mediaSession" in navigator) {
    navigator.mediaSession.metadata = new MediaMetadata({
      title: track.title,
      artist: track.artist,
      album: track.album,
      artwork: track.cover ? [{ src: artwork(track.cover), type: "image/webp", sizes: "500x500" }] : [],
    });
  }
}

function shuffle<T>(list: T[]): T[] {
  const a = [...list];
  for (let i = a.length - 1; i > 0; i--) {
    const j = Math.floor(Math.random() * (i + 1));
    [a[i], a[j]] = [a[j], a[i]];
  }
  return a;
}

export const music = {
  play(tracks: Track[], index = 0, shuffled = false) {
    if (!tracks.length) return;
    failures = 0;
    set({
      queue: shuffled ? shuffle(tracks) : tracks,
      original: shuffled ? tracks : [],
      shuffled,
      index: shuffled ? 0 : index,
    });
    load(true);
  },
  toggle() {
    const track = currentTrack(get());
    if (!track) return;
    // Before it starts to sound, a station is still paused for the browser.
    if (track.stream && (get().playing || !audio.paused)) disconnect();
    else if (!audio.src || track.stream) load(true);
    else if (audio.paused) void audio.play().catch(() => undefined);
    else audio.pause();
  },
  pause() {
    if (!currentTrack(get())?.stream) audio.pause();
    else if (audio.src) disconnect();
  },
  jump(index: number) {
    set({ index });
    load(true);
  },
  next(automatic = false) {
    const s = get();
    if (automatic && s.repeat === "one") {
      restart();
      audio.currentTime = 0;
      void audio.play().catch(() => undefined);
    } else if (s.index + 1 < s.queue.length) {
      music.jump(s.index + 1);
    } else if (s.repeat === "all" || !automatic) {
      music.jump(0);
    } else {
      set({ playing: false });
    }
  },
  previous() {
    const { index, queue } = get();
    // A station has no beginning to go back to.
    if (queue[index]?.stream) music.jump(index > 0 ? index - 1 : queue.length - 1);
    else if (audio.currentTime > 3 || index === 0) audio.currentTime = 0;
    else music.jump(index - 1);
  },
  seek(t: number) {
    if (currentTrack(get())?.stream) return;
    if (!audio.src) load(false);
    audio.currentTime = t;
    set({ time: t });
  },
  setVolume(volume: number) {
    audio.volume = volume;
    audio.muted = false;
    set({ volume, muted: false });
  },
  toggleMute() {
    audio.muted = !audio.muted;
    set({ muted: audio.muted });
  },
  cycleRepeat() {
    const order: Repeat[] = ["off", "all", "one"];
    set((s) => ({ repeat: order[(order.indexOf(s.repeat) + 1) % 3] }));
  },
  toggleShuffle() {
    const s = get();
    const track = currentTrack(s);
    if (!track) return;
    if (s.shuffled) {
      const queue = s.original.length ? s.original : s.queue;
      set({ queue, original: [], shuffled: false, index: Math.max(queue.indexOf(track), 0) });
    } else {
      const rest = s.queue.filter((_, i) => i !== s.index);
      set({ original: s.queue, queue: [track, ...shuffle(rest)], index: 0, shuffled: true });
    }
  },
  enqueue(tracks: Track[], next = false) {
    const s = get();
    if (!s.queue.length) return music.play(tracks);
    const at = next ? s.index + 1 : s.queue.length;
    set({
      queue: s.queue.toSpliced(at, 0, ...tracks),
      original: s.original.length ? [...s.original, ...tracks] : [],
    });
    toast(next ? "Playing next" : "Added to queue");
  },
  remove(i: number) {
    const s = get();
    const queue = s.queue.toSpliced(i, 1);
    const original = s.original.filter((t) => t !== s.queue[i]);
    if (i === s.index) {
      set({ queue, original, index: Math.min(i, Math.max(queue.length - 1, 0)) });
      load(s.playing);
    } else {
      set({ queue, original, index: i < s.index ? s.index - 1 : s.index });
    }
  },
  move(from: number, to: number) {
    const s = get();
    if (from === to || to < 0 || to >= s.queue.length) return;
    const track = currentTrack(s);
    const queue = [...s.queue];
    queue.splice(to, 0, ...queue.splice(from, 1));
    let index = s.index;
    if (from === s.index) index = to;
    else if (from < s.index && to >= s.index) index--;
    else if (from > s.index && to <= s.index) index++;
    if (track) set({ queue, index });
  },
  clear() {
    set({ queue: [], original: [], index: 0, shuffled: false });
    load(false);
  },
};

audio.addEventListener("play", () => set({ playing: true }));
audio.addEventListener("pause", () => set({ playing: false }));
audio.addEventListener("timeupdate", () => {
  set({ time: audio.currentTime });
  listen();
});
audio.addEventListener("durationchange", () => {
  if (Number.isFinite(audio.duration)) set({ duration: audio.duration });
});
/** Last time a station was joined again after its connection was lost. */
let rejoined = 0;
function lost(track: Track) {
  if (Date.now() - rejoined > 20_000) {
    rejoined = Date.now();
    load(true);
    return;
  }
  disconnect();
  toast(`“${track.title}” isn't broadcasting right now`, true);
}
audio.addEventListener("ended", () => {
  const track = currentTrack(get());
  if (track?.stream) lost(track);
  else music.next(true);
});
audio.addEventListener("playing", () => {
  failures = 0;
  const s = get();
  const next = s.queue[s.index + 1];
  if (next && !next.stream) {
    const src = url(next);
    if (!upcoming.src.endsWith(src)) upcoming.src = src;
  }
});
audio.addEventListener("error", () => {
  const track = currentTrack(get());
  if (!track || !audio.src) return;
  if (track.stream) return lost(track);
  if (!undecodable.has(track.id) && !audio.src.includes("compatible")) {
    undecodable.add(track.id);
    load(true);
  } else {
    toast(`“${track.title}” can't be played`, true);
    // Stops instead of racing through a queue that can't be read at all.
    if (++failures < 5 && get().index + 1 < get().queue.length) music.next();
    else set({ playing: false });
  }
});

if ("mediaSession" in navigator) {
  const on = (action: MediaSessionAction, fn: MediaSessionActionHandler) => {
    try {
      navigator.mediaSession.setActionHandler(action, fn);
    } catch {
      // Not every browser knows every action.
    }
  };
  on("play", () => music.toggle());
  on("pause", () => music.pause());
  on("nexttrack", () => music.next());
  on("previoustrack", () => music.previous());
  on("seekto", (d) => d.seekTime !== undefined && music.seek(d.seekTime));
}

let lastSaved = "";
useMusic.subscribe((s) => {
  const key = `${s.index}|${s.volume}|${s.repeat}|${s.queue.length}|${s.queue[0]?.id}|${s.queue.at(-1)?.id}`;
  if (key === lastSaved) return;
  lastSaved = key;
  // Only a window around the current track, to stay within storage limits.
  const from = Math.max(0, s.index - 50);
  const data = { queue: s.queue.slice(from, from + 500), index: s.index - from, volume: s.volume, repeat: s.repeat };
  try {
    localStorage.setItem(STORE, JSON.stringify(data));
  } catch {
    localStorage.removeItem(STORE);
  }
});
