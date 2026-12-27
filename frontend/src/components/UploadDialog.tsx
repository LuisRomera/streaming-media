import { useQuery } from "@tanstack/react-query";
import { AlertCircle, Check, FolderUp, Lock, Upload, X } from "lucide-react";
import { useEffect, useMemo, useRef, useState } from "react";
import { Link } from "react-router";
import { create } from "zustand";
import { api, ApiError } from "../lib/api";
import { bytes, count } from "../lib/format";
import type { LibraryKind } from "../lib/types";
import { attempt } from "../lib/ui";
import { droppedFiles, uploads } from "../lib/uploads";
import { Button, cx, Failure, IconButton, inputClass, Modal, Select, Spinner, Tabs } from "./ui";

const NAMES: [LibraryKind, string][] = [
  ["movies", "Movies"],
  ["shows", "TV shows"],
  ["documentaries", "Documentaries"],
  ["photos", "Photos & videos"],
  ["music", "Music"],
];
const VIDEOS = "video/*,.mkv,.avi,.m2ts,.ts,.srt,.vtt,.ass,.ssa";
const ACCEPT: Record<LibraryKind, string> = {
  movies: VIDEOS,
  shows: VIDEOS,
  documentaries: VIDEOS,
  photos: "image/*,video/*,.heic,.heif,.dng,.cr2,.cr3,.nef,.arw,.raf,.orf,.rw2",
  music: "audio/*,.flac,.ape,.opus",
};

interface Place {
  library_id: number;
  library: string;
  kind: LibraryKind;
  folder: string;
  name: string;
  writable: boolean;
  free: number | null;
}
interface Details {
  title: string;
  year: number | null;
  season: number | null;
  episode: string | null;
}
interface Planned extends Details {
  path: string | null;
  episodic: boolean;
  /** The video that these subtitles go with: its place in the list for the server, and its key here. */
  follows: number | null;
  exists: boolean;
  error: string | null;
  note: string | null;
}
interface Item {
  key: number;
  file: File;
  name: string;
  details?: Details;
}

const useDialog = create<{ kind: LibraryKind | null }>(() => ({ kind: null }));
export const openUpload = (kind: LibraryKind) => useDialog.setState({ kind });

export const UploadButton = ({ kind }: { kind: LibraryKind }) => (
  <Button compact variant="primary" icon={Upload} onClick={() => openUpload(kind)}>
    Upload
  </Button>
);

export function UploadHost() {
  const kind = useDialog((s) => s.kind);
  return kind && <UploadDialog first={kind} onClose={() => useDialog.setState({ kind: null })} />;
}

let nextKey = 1;

/** The value once it has stopped changing. */
function useSettled<T>(value: T, ms: number) {
  const [settled, setSettled] = useState(value);
  useEffect(() => {
    const t = setTimeout(() => setSettled(value), ms);
    return () => clearTimeout(t);
  }, [value, ms]);
  return settled;
}

/** Sends files to a library. The server says which folder and name each one gets. */
function UploadDialog({ first, onClose }: { first: LibraryKind; onClose: () => void }) {
  const [kind, setKind] = useState(first);
  const [folder, setFolder] = useState("");
  const [sub, setSub] = useState("");
  const [items, setItems] = useState<Item[]>([]);
  const [over, setOver] = useState(false);
  const files = useRef<HTMLInputElement>(null);
  const folders = useRef<HTMLInputElement>(null);

  const places = useQuery({ queryKey: ["upload-places"], queryFn: () => api.get<Place[]>("/uploads/places"), staleTime: 0 });
  const own = places.data?.filter((p) => p.kind === kind) ?? [];
  const place = own.find((p) => p.folder === folder) ?? own.find((p) => p.writable) ?? own[0];
  const loose = kind === "photos" || kind === "music";

  const asked = useMemo(() => ({ place, sub: loose ? sub : "", items }), [place, sub, loose, items]);
  const settled = useSettled(asked, 250);
  const plan = useQuery({
    queryKey: [
      "upload-plan",
      settled.place?.library_id,
      settled.place?.folder,
      settled.sub,
      settled.items.map((i) => [i.key, i.details]),
    ],
    enabled: settled.items.length > 0 && !!settled.place?.writable,
    gcTime: 0,
    staleTime: Infinity,
    retry: false,
    placeholderData: (old: Map<number, Planned> | undefined) => old,
    queryFn: async () => {
      const r = await api.post<{ files: Planned[] }>("/uploads/plan", {
        library_id: settled.place!.library_id,
        folder: settled.place!.folder,
        sub: settled.sub,
        files: settled.items.map((i) => ({ name: i.name, size: i.file.size, details: i.details })),
      });
      return new Map(
        settled.items.map((i, n) => {
          const p = r.files[n]!;
          return [i.key, { ...p, follows: p.follows == null ? null : settled.items[p.follows]!.key }];
        }),
      );
    },
  });
  const planOf = (i: Item) => plan.data?.get(i.key);
  const ready = items.filter((i) => planOf(i)?.path && !planOf(i)!.exists);
  const size = ready.reduce((n, i) => n + i.file.size, 0);
  const upToDate = settled === asked && !plan.isFetching && !plan.error;
  const full = place?.free != null && size > place.free;

  const add = (list: { file: File; name: string }[]) =>
    setItems((old) => {
      const seen = new Set(old.map((i) => `${i.name}|${i.file.size}`));
      // Folders bring files of the system that nobody chose.
      const fresh = list.filter((f) => !f.name.split("/").some((p) => p.startsWith(".")) && !seen.has(`${f.name}|${f.file.size}`));
      return [...old, ...fresh.map((f) => ({ key: nextKey++, ...f }))];
    });
  const pick = (input: HTMLInputElement) => {
    add([...(input.files ?? [])].map((file) => ({ file, name: file.webkitRelativePath || file.name })));
    input.value = "";
  };
  const edit = (item: Item, change: Partial<Details>) => {
    const now = (i: Item): Details | undefined => i.details ?? planOf(i);
    const old = now(item);
    if (!old) return;
    const whole = "title" in change || "year" in change;
    setItems((all) =>
      all.map((i) => {
        const d = now(i);
        // The episodes of a show are corrected together.
        const together = whole && kind === "shows" && d && d.title === old.title && d.year === old.year;
        if (i.key !== item.key && !together) return i;
        const { title, year, season, episode } = d ?? old;
        return { ...i, details: { title, year, season, episode, ...change } };
      }),
    );
  };
  const start = () => {
    uploads.add(
      place!.folder,
      // The date of the file is the only one that some photos have. A film is new when it arrives.
      ready.map((i) => ({ file: i.file, name: planOf(i)!.path!, modified: kind === "photos" ? i.file.lastModified : undefined })),
    );
    onClose();
  };

  const variable = kind === "photos" ? "PHOTOS_MODE=rw" : "MEDIA_MODE=rw";
  const old = places.error instanceof ApiError && places.error.status === 404;
  const troubles = items.filter((i) => planOf(i)?.error || planOf(i)?.exists);
  const rows = loose ? troubles : items.filter((i) => planOf(i)?.follows == null);
  return (
    <Modal
      wide
      title="Upload"
      onClose={onClose}
      footer={
        items.length > 0 &&
        place?.writable && (
          <>
            <span className="mr-auto self-center text-[13px] text-faint">
              {full ? <span className="text-danger">Not enough space: {bytes(place.free!)} free</span> : ready.length > 0 && bytes(size)}
            </span>
            <Button variant="ghost" onClick={() => setItems([])}>
              Clear
            </Button>
            <Button variant="primary" icon={Upload} busy={!upToDate && !plan.error} disabled={!upToDate || !ready.length || full} onClick={start}>
              {ready.length ? `Upload ${count(ready.length, "file")}` : "Upload"}
            </Button>
          </>
        )
      }
    >
      <div className="mb-5 max-sm:hidden">
        <Tabs value={kind} onChange={setKind} tabs={NAMES} />
      </div>
      <div className="mb-4 sm:hidden">
        <Select label="Type" value={kind} onChange={setKind} options={NAMES} />
      </div>
      {places.error ? (
        <Failure error={old ? new Error("Your server needs an update for this.") : places.error} retry={() => void places.refetch()} />
      ) : !places.data ? (
        <Spinner className="py-10" />
      ) : !place ? (
        <p className="py-8 text-center text-sm text-soft">
          There is no library of this type yet.{" "}
          <Link to="/libraries" onClick={onClose} className="text-accent hover:underline">
            Add one
          </Link>{" "}
          with the folder where they should be kept.
        </p>
      ) : (
        <>
          {(own.length > 1 || loose) && (
            <div className="mb-4 flex flex-wrap items-center gap-3 text-sm">
              {own.length > 1 && (
                <Select
                  label="Save in"
                  value={place.folder}
                  onChange={setFolder}
                  options={own.map((p): [string, string] => [p.folder, p.library === p.name ? p.name : `${p.library} · ${p.name}`])}
                />
              )}
              {loose && place.writable && (
                <input
                  aria-label="Folder"
                  placeholder={kind === "photos" ? "Folder (optional): 2026/Summer" : "Folder (optional): Artist/Album"}
                  value={sub}
                  onChange={(e) => setSub(e.target.value)}
                  className={cx(inputClass, "min-w-56 flex-1")}
                />
              )}
            </div>
          )}
          {!place.writable ? (
            <div className="flex gap-3 rounded-2xl bg-ink/6 p-4 text-sm text-soft">
              <Lock size={18} className="mt-0.5 shrink-0" />
              <p>
                The server can only read <span className="break-all text-ink">{place.folder}</span>. To upload files, put{" "}
                <code className="text-ink">{variable}</code> in the <code className="text-ink">.env</code> file of the server and start it again with{" "}
                <code className="text-ink">docker compose up -d</code>.
              </p>
            </div>
          ) : (
            <div
              onDragOver={(e) => {
                e.preventDefault();
                setOver(true);
              }}
              onDragLeave={() => setOver(false)}
              onDrop={(e) => {
                e.preventDefault();
                setOver(false);
                void attempt(async () => add(await droppedFiles(e.dataTransfer)));
              }}
              className={cx(
                "flex flex-wrap items-center justify-center gap-2.5 rounded-2xl border-2 border-dashed px-4 transition-colors",
                items.length ? "py-4" : "py-12",
                over ? "border-accent bg-accent/10" : "border-ink/15",
              )}
            >
              {!items.length && <p className="mb-2 w-full text-center text-sm text-soft max-sm:hidden">Drop files or folders here, or choose them</p>}
              <Button variant={items.length ? "default" : "primary"} icon={Upload} onClick={() => files.current?.click()}>
                {items.length ? "Add files" : "Choose files"}
              </Button>
              <Button icon={FolderUp} className="max-sm:hidden" onClick={() => folders.current?.click()}>
                {items.length ? "Add folder" : "Choose folder"}
              </Button>
              <input ref={files} type="file" multiple hidden accept={ACCEPT[kind]} onChange={(e) => pick(e.target)} />
              <input
                ref={(el) => {
                  folders.current = el;
                  el?.setAttribute("webkitdirectory", "");
                }}
                type="file"
                hidden
                onChange={(e) => pick(e.target)}
              />
            </div>
          )}
          {place.writable && plan.error && items.length > 0 && <p className="mt-4 text-sm text-danger">{(plan.error as Error).message}</p>}
          {place.writable && items.length > 0 && (
            <>
              {loose && ready.length > 0 && (
                <p className="mt-4 flex items-center gap-2 text-sm">
                  <Check size={16} className="text-accent" /> {count(ready.length, "file")} ready
                </p>
              )}
              <ul className="mt-4 space-y-2.5">
                {rows.slice(0, 200).map((i) => (
                  <Row
                    key={i.key}
                    item={i}
                    plan={planOf(i)}
                    followers={items.filter((o) => planOf(o)?.follows === i.key).length}
                    editable={!loose}
                    onEdit={(c) => edit(i, c)}
                    onRemove={() => setItems(items.filter((o) => o.key !== i.key))}
                  />
                ))}
              </ul>
              {rows.length > 200 && <p className="mt-3 text-sm text-faint">And {count(rows.length - 200, "more file")}.</p>}
            </>
          )}
        </>
      )}
    </Modal>
  );
}

const number = (text: string) => (/^\d+$/.test(text.trim()) ? Number(text) : null);

function Row({
  item,
  plan,
  followers,
  editable,
  onEdit,
  onRemove,
}: {
  item: Item;
  plan?: Planned;
  followers: number;
  editable: boolean;
  onEdit: (c: Partial<Details>) => void;
  onRemove: () => void;
}) {
  const d = item.details ?? plan;
  const usable = editable && plan && plan.error !== "It isn't a video";
  const field = (label: string, value: string | number | null, change: (v: string) => void, className: string, numeric = true) => (
    <label className={cx("block text-xs text-faint", className)}>
      <span className="mb-1 block">{label}</span>
      <input value={value ?? ""} inputMode={numeric ? "numeric" : undefined} onChange={(e) => change(e.target.value)} className={inputClass} />
    </label>
  );
  return (
    <li className="rounded-2xl bg-ink/5 py-3 pr-2 pl-4">
      <div className="flex items-center gap-2">
        <span className="min-w-0 flex-1 truncate text-[13px] text-soft" title={item.name}>
          {item.name}
          <span className="ml-2 text-faint">{bytes(item.file.size)}</span>
        </span>
        <IconButton icon={X} size={15} label={`Remove ${item.name}`} onClick={onRemove} />
      </div>
      {usable && d && (
        <div className="mt-1.5 mr-2 flex flex-wrap gap-2.5">
          {field("Title", d.title, (title) => onEdit({ title }), "min-w-44 flex-1", false)}
          {field("Year", d.year, (v) => onEdit({ year: number(v) }), "w-19")}
          {plan.episodic && field("Season", d.season, (v) => onEdit({ season: number(v) }), "w-16")}
          {plan.episodic && field("Episode", d.episode, (episode) => onEdit({ episode }), "w-19")}
        </div>
      )}
      {plan && (
        <p className={cx("mt-2 mr-2 text-xs break-words", plan.error ? "text-danger" : "text-faint")}>
          {plan.error ? (
            <>
              <AlertCircle size={13} className="mr-1.5 inline align-[-2px]" />
              {plan.error}
            </>
          ) : plan.exists ? (
            "Already on the server: it won't be sent again"
          ) : (
            <>
              → {plan.path}
              {followers > 0 && ` · with ${count(followers, "subtitle")}`}
              {plan.note && <span className="mt-1 block text-accent">{plan.note}</span>}
            </>
          )}
        </p>
      )}
    </li>
  );
}
