import { createEffect, createSignal, onCleanup } from "solid-js";
import { buildChunks, findByStart, type Bucket, type Chunk } from "../../frontend/src/lib/timeline";
import type { Photo } from "../../frontend/src/lib/types";
import { api } from "./api";
import { load } from "./ui";

export type PhotoFilter = Record<string, string | number | boolean>;
/** A timeline of any size: only the parts that are seen are asked for. */
export interface PhotoSource {
  count: () => number;
  get: (index: number) => Photo | undefined;
  need: (from: number, to: number) => void;
}

export function photoSource(filter: PhotoFilter) {
  const buckets = load(() => api.get<Bucket[]>("/photos/buckets", filter), true);
  const [version, bump] = createSignal(0);
  let chunks: Chunk[] = [];
  let loaded = new Map<number, Photo[]>();
  let pending = new Set<number>();
  let gone = false;
  let shape = "";
  onCleanup(() => (gone = true));
  createEffect(() => {
    const list = buckets.data() ?? [];
    // The same answer, when coming back to the screen, keeps what there was.
    const now = JSON.stringify(list);
    if (now === shape) return;
    shape = now;
    chunks = buildChunks(list);
    loaded = new Map();
    pending = new Set();
    bump((n) => n + 1);
  });
  const ask = (i: number) => {
    if (loaded.has(i) || pending.has(i)) return;
    pending.add(i);
    const c = chunks[i];
    const into = loaded;
    const asked = pending;
    void api
      .get<Photo[]>("/photos/items", { ...filter, from: c.from, to: c.to, offset: c.offset, limit: c.limit })
      .then((items) => {
        into.set(i, items);
        if (!gone) bump((n) => n + 1);
      })
      .catch(() => undefined)
      .then(() => asked.delete(i));
  };
  const source: PhotoSource = {
    count: () => (buckets.data() ?? []).reduce((n, b) => n + b[1], 0),
    get: (index) => {
      version();
      if (!chunks.length || index < 0) return undefined;
      const i = findByStart(chunks, index);
      return loaded.get(i)?.[index - chunks[i].start];
    },
    need: (from, to) => {
      version();
      if (!chunks.length) return;
      for (let i = findByStart(chunks, Math.max(from, 0)); i <= findByStart(chunks, to); i++) ask(i);
    },
  };
  return { buckets, source };
}
/** A short list that is already here. */
export const fixedSource = (photos: Photo[]): PhotoSource => ({ count: () => photos.length, get: (i) => photos[i], need: () => undefined });
