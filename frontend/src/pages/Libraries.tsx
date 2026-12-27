import { useQuery } from "@tanstack/react-query";
import {
  AlertTriangle,
  BookOpen,
  Clapperboard,
  Folder,
  Image,
  LibraryBig,
  MoreHorizontal,
  Music,
  Pencil,
  Plus,
  RefreshCw,
  Trash2,
  Tv,
  X,
  type LucideIcon,
} from "lucide-react";
import { useState } from "react";
import { Link } from "react-router";
import { FolderPicker } from "../components/FolderPicker";
import { Button, cx, Empty, Failure, Field, IconButton, Menu, Modal, PageHeader, ProgressBar, Spinner, Switch } from "../components/ui";
import { api, queryClient } from "../lib/api";
import { useLive } from "../lib/events";
import { bytes, count, shortDateTime } from "../lib/format";
import type { Library, LibraryKind, SystemInfo } from "../lib/types";
import { attempt, confirm } from "../lib/ui";

const KINDS: [LibraryKind, string, LucideIcon][] = [
  ["movies", "Movies", Clapperboard],
  ["shows", "TV shows", Tv],
  ["documentaries", "Documentaries", BookOpen],
  ["music", "Music", Music],
  ["photos", "Photos", Image],
];
const PHASES: Record<string, string> = {
  scanning: "Reading files",
  metadata: "Fetching metadata",
  thumbnails: "Creating thumbnails",
  updating: "Updating",
};
const refresh = () => queryClient.invalidateQueries({ queryKey: ["libraries"] });

export function Libraries() {
  const { data, error, refetch } = useQuery({ queryKey: ["libraries"], queryFn: () => api.get<Library[]>("/libraries") });
  const { data: system } = useQuery({ queryKey: ["system"], queryFn: () => api.get<SystemInfo>("/system") });
  const [editing, setEditing] = useState<Library | "new" | null>(null);
  const enrich = useLive((s) => s.enrich);
  if (error) return <Failure error={error} retry={() => void refetch()} />;
  if (!data) return <Spinner />;
  const video = data.some((l) => l.kind !== "music" && l.kind !== "photos");
  const notes = [
    system && !system.ffmpeg && "ffmpeg is not installed on the server, so videos can't be analysed or converted.",
    ...(system?.watch_errors ?? []),
  ].filter((n) => typeof n === "string");
  return (
    <>
      <PageHeader title="Libraries">
        <Button variant="primary" icon={Plus} onClick={() => setEditing("new")}>
          Add library
        </Button>
      </PageHeader>
      {notes.map((n) => (
        <p key={n} className="mb-4 flex max-w-3xl gap-3 rounded-2xl bg-panel px-5 py-4 text-sm text-soft">
          <AlertTriangle className="mt-0.5 size-4 shrink-0 text-accent" />
          {n}
        </p>
      ))}
      {video && system && !system.tmdb && (
        <p className="mb-4 flex max-w-3xl gap-3 rounded-2xl bg-panel px-5 py-4 text-sm text-soft">
          <AlertTriangle className="mt-0.5 size-4 shrink-0 text-accent" />
          <span>
            Movies and shows have no posters or plots because there is no TMDB key.{" "}
            <Link to="/settings" className="text-accent hover:underline">
              Add one in Settings
            </Link>
          </span>
        </p>
      )}
      {data.length === 0 ? (
        <Empty icon={LibraryBig} title="No libraries yet">
          A library is one or more server folders with the same type of content.
        </Empty>
      ) : (
        <>
        {system && <Totals counts={system.counts} />}
        <div className="grid gap-4 lg:grid-cols-2 2xl:grid-cols-3">
          {data.map((l) => (
            <LibraryCard key={l.id} lib={l} onEdit={() => setEditing(l)} />
          ))}
        </div>
        </>
      )}
      {system && (
        <p className="mt-8 text-[13px] text-faint">
          Version {system.version}
          {system.remote_url && ` · Away from home: ${system.remote_url}`}
          {enrich && ` · Fetching music details: ${enrich.current}`}
        </p>
      )}
      {editing && <Editor lib={editing === "new" ? null : editing} onClose={() => setEditing(null)} />}
    </>
  );
}

/** What there is in the whole server, in large numbers. */
function Totals({ counts }: { counts: SystemInfo["counts"] }) {
  const all: [number, string][] = [
    [counts.movies, "movies"],
    [counts.shows, "TV shows"],
    [counts.documentaries, "documentaries"],
    [counts.photos, "photos"],
    [counts.tracks, "tracks"],
  ];
  const figures = [...all.filter(([n]) => n > 0).map(([n, what]) => [n.toLocaleString(), what]), [bytes(counts.bytes), "on disk"]];
  return (
    <dl className="mb-6 flex flex-wrap gap-x-9 gap-y-4">
      {figures.map(([n, what]) => (
        <div key={what} className="flex flex-col-reverse">
          <dt className="text-xs text-faint">{what}</dt>
          <dd className="display text-xl tabular-nums">{n}</dd>
        </div>
      ))}
    </dl>
  );
}

function LibraryCard({ lib, onEdit }: { lib: Library; onEdit: () => void }) {
  const job = useLive((s) => s.jobs[lib.id]);
  const [errors, setErrors] = useState(false);
  const Icon = KINDS.find((k) => k[0] === lib.kind)?.[2] ?? Folder;
  const scan = (mode: string) => attempt(() => api.post(`/libraries/${lib.id}/scan`, { mode }));
  const remove = async () => {
    const yes = await confirm({
      title: `Remove “${lib.name}”?`,
      body: "The files on disk are not touched. Watch progress, playlist entries, favorites and albums that refer to this library are lost.",
      action: "Remove library",
      danger: true,
    });
    if (yes && (await attempt(() => api.delete(`/libraries/${lib.id}`), "Library removed"))) void queryClient.invalidateQueries();
  };
  return (
    <section className="flex flex-col rounded-3xl bg-panel p-6">
      <div className="flex items-center gap-3">
        <span className="flex size-10 shrink-0 items-center justify-center rounded-full bg-raised text-soft">
          <Icon className="size-5" strokeWidth={1.7} />
        </span>
        <div className="min-w-0 flex-1">
          <h2 className="truncate text-[15px] font-medium">{lib.name}</h2>
          <p className="mt-0.5 text-xs text-faint">
            {count(lib.files, "file")} · {bytes(lib.bytes)}
            {lib.last_scan_at && ` · scanned ${shortDateTime(lib.last_scan_at)}`}
          </p>
        </div>
        <Menu
          icon={MoreHorizontal}
          label={`Options for ${lib.name}`}
          items={[
            { label: "Edit", icon: Pencil, onSelect: onEdit },
            { label: lib.kind === "music" ? "Refresh tags and metadata" : "Refresh all metadata", icon: RefreshCw, onSelect: () => void scan("metadata") },
            lib.kind !== "music" && { label: "Recreate thumbnails", icon: Image, onSelect: () => void scan("thumbnails") },
            { label: "Remove library", icon: Trash2, danger: true, onSelect: () => void remove() },
          ]}
        />
      </div>
      <ul className="mt-4 space-y-1 text-sm text-soft">
        {lib.folders.map((f) => (
          <li key={f} className="flex items-center gap-2 break-all">
            <Folder className="size-4 shrink-0 text-faint" />
            {f}
          </li>
        ))}
      </ul>
      {lib.errors > 0 && (
        <button type="button" onClick={() => setErrors(true)} className="mt-3 self-start text-sm text-danger hover:underline">
          {count(lib.errors, "file")} could not be read
        </button>
      )}
      <div className="mt-auto flex min-h-10 pt-5 items-center justify-between gap-4">
        {job ? (
          <div className="min-w-0 flex-1 text-xs text-soft">
            <div className="mb-1.5 flex justify-between gap-3">
              <span className="truncate">
                {PHASES[job.phase] ?? job.phase}
                {job.current && <span className="text-faint"> · {job.current}</span>}
              </span>
              <span className="shrink-0 tabular-nums">
                {job.done.toLocaleString()} / {job.total.toLocaleString()}
              </span>
            </div>
            <ProgressBar value={job.total ? job.done / job.total : null} />
          </div>
        ) : (
          <Switch
            label="Watch for changes"
            checked={lib.watch}
            onChange={(watch) => void attempt(() => api.patch(`/libraries/${lib.id}`, { watch })).then(refresh)}
          />
        )}
        {job ? (
          <Button variant="ghost" onClick={() => void attempt(() => api.delete(`/libraries/${lib.id}/scan`))}>
            Stop
          </Button>
        ) : (
          <Button icon={RefreshCw} onClick={() => void scan("scan")}>
            Scan
          </Button>
        )}
      </div>
      {errors && <Errors lib={lib} onClose={() => setErrors(false)} />}
    </section>
  );
}

function Errors({ lib, onClose }: { lib: Library; onClose: () => void }) {
  const { data } = useQuery({
    queryKey: ["library-errors", lib.id],
    queryFn: () => api.get<{ path: string; error: string }[]>(`/libraries/${lib.id}/errors`),
    staleTime: 0,
  });
  return (
    <Modal title="Files that could not be read" onClose={onClose} wide>
      {!data ? (
        <Spinner />
      ) : (
        <ul className="space-y-3 text-sm">
          {data.map((e) => (
            <li key={e.path}>
              <div className="break-all">{e.path}</div>
              <div className="text-xs break-words text-faint">{e.error}</div>
            </li>
          ))}
        </ul>
      )}
    </Modal>
  );
}

function Editor({ lib, onClose }: { lib: Library | null; onClose: () => void }) {
  const [kind, setKind] = useState<LibraryKind>(lib?.kind ?? "movies");
  const [name, setName] = useState(lib?.name ?? "");
  const [folders, setFolders] = useState<string[]>(lib?.folders ?? []);
  const [watch, setWatch] = useState(lib?.watch ?? true);
  const [picking, setPicking] = useState(false);
  const [busy, setBusy] = useState(false);
  const fallback = KINDS.find((k) => k[0] === kind)?.[1] ?? "";
  const save = async () => {
    setBusy(true);
    const body = { name: name.trim() || fallback, folders, watch };
    const same = lib && lib.folders.join("\n") === folders.join("\n");
    const ok = await attempt(() =>
      lib ? api.patch(`/libraries/${lib.id}`, same ? { ...body, folders: undefined } : body) : api.post("/libraries", { ...body, kind }),
    );
    setBusy(false);
    if (ok) {
      void refresh();
      onClose();
    }
  };
  return (
    <>
      <Modal
        title={lib ? "Edit library" : "Add library"}
        onClose={onClose}
        footer={
          <>
            <Button variant="ghost" onClick={onClose}>
              Cancel
            </Button>
            <Button variant="primary" busy={busy} disabled={folders.length === 0} onClick={() => void save()}>
              {lib ? "Save" : "Add library"}
            </Button>
          </>
        }
      >
        {!lib && (
          <fieldset className="mb-5">
            <legend className="mb-1.5 text-sm text-soft">Type</legend>
            <div className="grid grid-cols-2 gap-2 sm:grid-cols-3">
              {KINDS.map(([k, text, Icon]) => (
                <button
                  key={k}
                  type="button"
                  aria-pressed={k === kind}
                  onClick={() => setKind(k)}
                  className={cx(
                    "flex items-center gap-2 rounded-xl border-2 px-3 py-3 text-sm whitespace-nowrap",
                    k === kind ? "border-accent text-ink" : "border-line text-soft hover:text-ink",
                  )}
                >
                  <Icon size={16} className="shrink-0" />
                  <span className="truncate">{text}</span>
                </button>
              ))}
            </div>
          </fieldset>
        )}
        <Field label="Name" placeholder={fallback} value={name} onChange={(e) => setName(e.target.value)} />
        <div className="mt-5 mb-1.5 text-sm text-soft">Folders</div>
        <ul className="mb-2 space-y-1">
          {folders.map((f) => (
            <li key={f} className="flex items-center gap-2 rounded-xl bg-bg py-1 pr-1 pl-3 text-sm">
              <span className="min-w-0 flex-1 break-all">{f}</span>
              <IconButton icon={X} size={16} label={`Remove ${f}`} onClick={() => setFolders(folders.filter((x) => x !== f))} />
            </li>
          ))}
        </ul>
        <Button icon={Plus} onClick={() => setPicking(true)}>
          Add folder
        </Button>
        <div className="mt-5">
          <Switch label="Watch for changes and update automatically" checked={watch} onChange={setWatch} />
        </div>
      </Modal>
      {picking && (
        <FolderPicker
          title="Choose a folder"
          action="Use this folder"
          onClose={() => setPicking(false)}
          onPick={(p) => {
            setPicking(false);
            if (!folders.includes(p)) setFolders([...folders, p]);
          }}
        />
      )}
    </>
  );
}
