import { useQuery } from "@tanstack/react-query";
import { useEffect, useMemo, useReducer } from "react";
import { api, queryClient } from "./api";
import { buildChunks, findByStart, type Bucket, type Chunk } from "./timeline";
import type { Photo, PhotoFilter } from "./types";
import { attempt } from "./ui";

/** Random access to a timeline of any size, loading only the chunks that are needed. */
export interface PhotoSource {
  count: number;
  buckets: Bucket[];
  get: (index: number) => Photo | undefined;
  /** Loads the chunks covering a range of indexes. */
  load: (from: number, to: number) => Promise<void>;
  range: (from: number, to: number) => Promise<Photo[]>;
}

export function usePhotoSource(filter: PhotoFilter) {
  const key = JSON.stringify(filter);
  const query = useQuery({
    queryKey: ["photos", "buckets", key],
    queryFn: ({ signal }) => api.get<Bucket[]>("/photos/buckets", { ...filter }, signal),
  });
  const buckets = query.data;
  const [version, bump] = useReducer((n: number) => n + 1, 0);

  const base = useMemo(() => {
    const params = JSON.parse(key) as PhotoFilter;
    const list = buckets ?? [];
    const chunks = buildChunks(list);
    const loaded = new Map<number, Photo[]>();
    const outdated = new Set<number>();
    const options = (c: Chunk) => ({
      queryKey: ["photos", "items", key, c.from, c.to, c.offset, c.limit],
      queryFn: () =>
        api.get<Photo[]>("/photos/items", { ...params, from: c.from, to: c.to, offset: c.offset, limit: c.limit }),
      staleTime: 5 * 60_000,
    });
    // Reuse what's cached, e.g. when coming back to the page.
    chunks.forEach((c, i) => {
      const data = queryClient.getQueryData<Photo[]>(options(c).queryKey);
      if (data) loaded.set(i, data);
      // Shown meanwhile, but fetched again once it scrolls into view.
      if (queryClient.getQueryState(options(c).queryKey)?.isInvalidated) outdated.add(i);
    });
    const pending = new Map<number, Promise<void>>();
    const loadChunk = (i: number) => {
      if (loaded.has(i) && !outdated.delete(i)) return Promise.resolve();
      let p = pending.get(i);
      if (!p) {
        p = queryClient
          .fetchQuery(options(chunks[i]))
          .then((items) => {
            loaded.set(i, items);
            bump();
          })
          .finally(() => pending.delete(i));
        pending.set(i, p);
      }
      return p;
    };
    const count = list.reduce((n, b) => n + b[1], 0);
    const get = (index: number) => {
      if (index < 0 || index >= count) return undefined;
      const i = findByStart(chunks, index);
      return loaded.get(i)?.[index - chunks[i].start];
    };
    const load = async (from: number, to: number) => {
      if (!chunks.length) return;
      const a = findByStart(chunks, Math.max(from, 0));
      const b = findByStart(chunks, Math.min(to, count - 1));
      const jobs = [];
      for (let i = a; i <= b; i++) jobs.push(loadChunk(i));
      await Promise.all(jobs);
    };
    const range = async (from: number, to: number) => {
      await load(from, to);
      const out: Photo[] = [];
      for (let i = from; i <= to; i++) {
        const p = get(i);
        if (p) out.push(p);
      }
      return out;
    };
    const update = (ids: Set<number>, change: Partial<Photo>) => {
      loaded.forEach((items, i) => {
        if (!items.some((p) => ids.has(p.id))) return;
        const next = items.map((p) => (ids.has(p.id) ? { ...p, ...change } : p));
        loaded.set(i, next);
        queryClient.setQueryData(options(chunks[i]).queryKey, next);
      });
      bump();
    };
    return { count, buckets: list, get, load, range, update };
  }, [buckets, key]);

  // A new object whenever more photos arrive, so that consumers render them.
  const source = useMemo(() => ({ ...base, version }), [base, version]);

  // Library changes invalidate the chunks too: drop those that aren't displayed.
  useEffect(() => () => queryClient.removeQueries({ queryKey: ["photos", "items", key], type: "inactive", stale: true }), [key]);

  return { source, query };
}

export type LoadedSource = ReturnType<typeof usePhotoSource>["source"];

export async function setFavorite(source: LoadedSource | null, ids: number[], favorite: boolean) {
  source?.update(new Set(ids), { f: favorite });
  const ok = await attempt(() => api.post("/photos/favorite", { ids, favorite }));
  if (!ok) source?.update(new Set(ids), { f: !favorite });
  void queryClient.invalidateQueries({ queryKey: ["photos", "buckets", JSON.stringify({ favorite: true })] });
  void queryClient.invalidateQueries({ queryKey: ["photo"] });
  void queryClient.removeQueries({ queryKey: ["photos", "items", JSON.stringify({ favorite: true })], type: "inactive" });
}

/** Turns a photo or video a quarter to the right, for every device. */
export async function rotate(source: LoadedSource, photo: Photo) {
  const rotation = (photo.r + 90) % 360;
  const ok = await attempt(() => api.put(`/files/${photo.id}/rotation`, { rotation }));
  if (!ok) return;
  source.update(new Set([photo.id]), { r: rotation, w: photo.h, h: photo.w });
  for (const key of ["photo", "home", "search", "playback"]) void queryClient.invalidateQueries({ queryKey: [key] });
}

/** Ids of everything matching a filter, newest first. */
export const allIds = (filter: PhotoFilter) => api.get<[number, boolean, number][]>("/photos/ids", { ...filter });
