import { createSignal } from "solid-js";
import { createStore } from "solid-js/store";
import type { Track } from "../../frontend/src/lib/types";
import { api } from "./api";
import { toast } from "./ui";

export type Repeat = "off" | "all" | "one";
interface State {
  queue: Track[];
  index: number;
  playing: boolean;
  repeat: Repeat;
  shuffled: boolean;
}
const [state, set] = createStore<State>({ queue: [], index: 0, playing: false, repeat: "off", shuffled: false });
export { state as player };
export const [time, setTime] = createSignal(0);
export const [length, setLength] = createSignal(0);
export const track = (): Track | undefined => state.queue[state.index];

const audio = new Audio();
audio.preload = "auto";
let original: Track[] = [];
let failures = 0;
let rejoined = 0;
const undecodable = new Set<number>();

const MIME: Record<string, string> = {
  mp3: "audio/mpeg", flac: "audio/flac", m4a: "audio/mp4", m4b: "audio/mp4", aac: "audio/aac",
  ogg: "audio/ogg", oga: "audio/ogg", opus: "audio/ogg; codecs=opus", wav: "audio/wav",
};
function url(t: Track): string {
  if (t.stream) return t.stream;
  const native = t.ext && MIME[t.ext] && audio.canPlayType(MIME[t.ext]) !== "" && !undecodable.has(t.id);
  return `/api/files/${t.id}/stream${native ? "" : "?compatible=true"}`;
}

// A track counts after 20 seconds, or half of it if it is shorter, as in the other applications.
let heard = 0;
let position = 0;
let counted = false;
function listen() {
  const step = audio.currentTime - position;
  position = audio.currentTime;
  if (step > 0 && step < 2) heard += step;
  const t = track();
  if (!t || t.stream || counted || !length() || heard < Math.min(length() / 2, 20)) return;
  counted = true;
  void api.post("/music/plays", { plays: [{ id: t.id, at: new Date().toISOString() }] }).catch(() => undefined);
}

function start() {
  heard = position = 0;
  counted = false;
  const t = track();
  if (!t) return;
  setTime(0);
  setLength(t.duration_ms / 1000);
  audio.src = url(t);
  void audio.play().catch(() => undefined);
}
/** A station goes on without us: playing it again joins it where it is by then. */
function disconnect() {
  audio.pause();
  audio.removeAttribute("src");
  audio.load();
  set("playing", false);
}
function mix<T>(list: T[]): T[] {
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
    original = tracks;
    set({ queue: shuffled ? mix(tracks) : tracks, index: shuffled ? 0 : index, shuffled });
    start();
  },
  toggle() {
    const t = track();
    if (!t) return;
    if (t.stream && (state.playing || !audio.paused)) disconnect();
    else if (!audio.getAttribute("src")) start();
    else if (audio.paused) void audio.play().catch(() => undefined);
    else audio.pause();
  },
  pause() {
    if (track()?.stream) disconnect();
    else audio.pause();
  },
  resume() {
    if (track() && !state.playing) music.toggle();
  },
  jump(index: number) {
    set("index", index);
    start();
  },
  next(automatic = false) {
    if (automatic && state.repeat === "one") start();
    else if (state.index + 1 < state.queue.length) music.jump(state.index + 1);
    else if (state.repeat === "all" || !automatic) music.jump(0);
    else set("playing", false);
  },
  previous() {
    if (track()?.stream) music.jump(state.index > 0 ? state.index - 1 : state.queue.length - 1);
    else if (audio.currentTime > 3 || state.index === 0) music.seek(0);
    else music.jump(state.index - 1);
  },
  seek(to: number) {
    if (track()?.stream) return;
    const t = Math.min(Math.max(to, 0), Math.max(length() - 1, 0));
    audio.currentTime = t;
    setTime(t);
  },
  cycleRepeat() {
    const order: Repeat[] = ["off", "all", "one"];
    set("repeat", order[(order.indexOf(state.repeat) + 1) % 3]);
  },
  toggleShuffle() {
    const t = track();
    if (!t) return;
    if (state.shuffled) set({ queue: original, index: Math.max(original.findIndex((x) => x.id === t.id), 0), shuffled: false });
    else set({ queue: [t, ...mix(state.queue.filter((_, i) => i !== state.index))], index: 0, shuffled: true });
  },
  stop() {
    disconnect();
    set({ queue: [], index: 0 });
  },
};

function lost(t: Track) {
  if (Date.now() - rejoined > 20_000) {
    rejoined = Date.now();
    start();
    return;
  }
  disconnect();
  toast(`“${t.title}” isn't broadcasting right now`);
}
audio.addEventListener("play", () => set("playing", true));
audio.addEventListener("pause", () => set("playing", false));
audio.addEventListener("playing", () => (failures = 0));
audio.addEventListener("timeupdate", () => {
  setTime(audio.currentTime);
  listen();
});
audio.addEventListener("durationchange", () => Number.isFinite(audio.duration) && setLength(audio.duration));
audio.addEventListener("ended", () => {
  const t = track();
  if (t?.stream) lost(t);
  else music.next(true);
});
audio.addEventListener("error", () => {
  const t = track();
  if (!t || !audio.getAttribute("src")) return;
  if (t.stream) return lost(t);
  if (!undecodable.has(t.id)) {
    undecodable.add(t.id);
    start();
    return;
  }
  toast(`“${t.title}” can't be played`);
  // Stops instead of racing through a queue that can't be read at all.
  if (++failures < 5 && state.index + 1 < state.queue.length) music.next();
  else set("playing", false);
});
