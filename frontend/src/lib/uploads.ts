import { create } from "zustand";
import { api, ApiError, errorText, queryClient } from "./api";

const CHUNK = 16 * 1024 * 1024;
const PARALLEL = 3;

export interface Upload {
  key: number;
  file: File;
  dir: string;
  name: string;
  sent: number;
  status: "waiting" | "uploading" | "done" | "error" | "conflict";
  message?: string;
  overwrite: boolean;
  /** Date of the file, for the copy to keep it. */
  modified?: number;
}

export const useUploads = create<{ items: Upload[] }>(() => ({ items: [] }));
const aborts = new Map<number, AbortController>();
let nextKey = 1;

const patch = (key: number, p: Partial<Upload>) =>
  useUploads.setState((s) => ({ items: s.items.map((u) => (u.key === key ? { ...u, ...p } : u)) }));

/** XMLHttpRequest because fetch doesn't report upload progress. */
function putChunk(url: string, body: Blob, signal: AbortSignal, onProgress: (n: number) => void) {
  return new Promise<{ offset: number; done: boolean }>((resolve, reject) => {
    const xhr = new XMLHttpRequest();
    const abort = () => xhr.abort();
    signal.addEventListener("abort", abort, { once: true });
    xhr.open("PUT", url);
    xhr.upload.onprogress = (e) => onProgress(e.loaded);
    xhr.onloadend = () => {
      signal.removeEventListener("abort", abort);
      if (signal.aborted) return reject(new DOMException("Aborted", "AbortError"));
      try {
        const data = JSON.parse(xhr.responseText || "{}") as { offset: number; done: boolean; error?: string };
        if (xhr.status === 200) resolve(data);
        else reject(new ApiError(xhr.status, data.error ?? "The connection was interrupted"));
      } catch {
        reject(new ApiError(xhr.status, "The connection was interrupted"));
      }
    };
    xhr.send(body);
  });
}

const pause = (ms: number) => new Promise((r) => setTimeout(r, ms));

async function run(u: Upload) {
  const abort = new AbortController();
  aborts.set(u.key, abort);
  patch(u.key, { status: "uploading", message: undefined, sent: 0 });
  let id: string | undefined;
  try {
    const created = await api.post<{ id: string; done: boolean }>("/fs/uploads", {
      dir: u.dir,
      name: u.name,
      size: u.file.size,
      overwrite: u.overwrite,
      modified: u.modified && new Date(u.modified).toISOString(),
    });
    id = created.id;
    let offset = 0;
    let done = created.done;
    let failures = 0;
    while (!done) {
      abort.signal.throwIfAborted();
      try {
        const start = offset;
        const r = await putChunk(
          `/api/fs/uploads/${id}?offset=${start}`,
          u.file.slice(start, start + CHUNK),
          abort.signal,
          (n) => patch(u.key, { sent: start + n }),
        );
        ({ offset, done } = r);
        failures = 0;
      } catch (e) {
        const fatal = e instanceof ApiError && [400, 401, 403, 404].includes(e.status);
        if (abort.signal.aborted || fatal || ++failures > 6) throw e;
        await pause(1000 * failures);
        // The server knows how much arrived before the interruption.
        offset = (await api.get<{ offset: number }>(`/fs/uploads/${id}`).catch(() => ({ offset }))).offset;
      }
    }
    patch(u.key, { status: "done", sent: u.file.size });
  } catch (e) {
    if (id) void api.delete(`/fs/uploads/${id}`).catch(() => undefined);
    if (!abort.signal.aborted) {
      const conflict = !id && e instanceof ApiError && e.status === 409;
      patch(u.key, { status: conflict ? "conflict" : "error", message: errorText(e) });
    }
  } finally {
    aborts.delete(u.key);
    void queryClient.invalidateQueries({ queryKey: ["fs", "list", u.dir] });
    pump();
  }
}

function pump() {
  const { items } = useUploads.getState();
  let free = PARALLEL - items.filter((u) => u.status === "uploading").length;
  for (const u of items) {
    if (free <= 0) break;
    if (u.status === "waiting") {
      free--;
      void run(u);
    }
  }
}

export const uploads = {
  add(dir: string, files: { file: File; name: string; modified?: number }[]) {
    const items = files.map(
      ({ file, name, modified }): Upload => ({ key: nextKey++, file, name, modified, dir, sent: 0, status: "waiting", overwrite: false }),
    );
    useUploads.setState((s) => ({ items: [...s.items, ...items] }));
    pump();
  },
  retry(key: number, overwrite: boolean) {
    patch(key, { status: "waiting", overwrite });
    pump();
  },
  remove(key: number) {
    aborts.get(key)?.abort();
    useUploads.setState((s) => ({ items: s.items.filter((u) => u.key !== key) }));
    pump();
  },
  clearFinished: () => useUploads.setState((s) => ({ items: s.items.filter((u) => u.status !== "done") })),
  cancelAll() {
    useUploads.setState({ items: [] });
    aborts.forEach((a) => a.abort());
  },
};

window.addEventListener("beforeunload", (e) => {
  if (aborts.size) e.preventDefault();
});

/** Collects dropped files, walking into dropped folders. */
export async function droppedFiles(data: DataTransfer): Promise<{ file: File; name: string }[]> {
  // Entries must be read synchronously, before the first await.
  const entries = [...data.items].map((i) => i.webkitGetAsEntry()).filter((e) => e !== null);
  const out: { file: File; name: string }[] = [];
  const walk = async (entry: FileSystemEntry, prefix: string): Promise<void> => {
    if (entry.isFile) {
      const file = await new Promise<File>((ok, no) => (entry as FileSystemFileEntry).file(ok, no));
      out.push({ file, name: prefix + entry.name });
    } else if (entry.isDirectory) {
      const reader = (entry as FileSystemDirectoryEntry).createReader();
      // readEntries returns at most 100 entries per call.
      for (;;) {
        const batch = await new Promise<FileSystemEntry[]>((ok, no) => reader.readEntries(ok, no));
        if (!batch.length) break;
        for (const e of batch) await walk(e, `${prefix}${entry.name}/`);
      }
    }
  };
  for (const e of entries) await walk(e, "");
  return out;
}
