import {
  Archive,
  ArrowDown,
  ArrowUp,
  Captions,
  Check,
  ChevronRight,
  Clapperboard,
  Copy,
  Download,
  Eye,
  EyeOff,
  File as FileIcon,
  FileText,
  Folder,
  FolderInput,
  FolderPlus,
  FolderUp,
  HardDrive,
  Lock,
  Image,
  Info,
  MoreHorizontal,
  Music,
  Pencil,
  Trash2,
  Upload,
  X,
  type LucideIcon,
} from "lucide-react";
import { useEffect, useMemo, useRef, useState } from "react";
import { Link, useSearchParams } from "react-router";
import { DetailsEditor } from "../components/DetailsEditor";
import { FolderPicker, useListing, useRoots } from "../components/FolderPicker";
import { VirtualList } from "../components/scroll";
import { Button, cx, Empty, Failure, IconButton, linkButton, Menu, PageHeader, ProgressBar, Spinner } from "../components/ui";
import { api, download, downloadZip, fsDownload, queryClient } from "../lib/api";
import { bytes, count, shortDateTime } from "../lib/format";
import type { FsEntry } from "../lib/types";
import { attempt, confirm, prompt } from "../lib/ui";
import { droppedFiles, uploads } from "../lib/uploads";

const ICONS: Record<string, LucideIcon> = {
  folder: Folder,
  video: Clapperboard,
  audio: Music,
  photo: Image,
  subtitle: Captions,
  archive: Archive,
  document: FileText,
};
export { ICONS as FILE_ICONS };
const refresh = () => queryClient.invalidateQueries({ queryKey: ["fs"] });
/** Hidden files and NAS housekeeping folders. */
const system = (name: string) => /^[.@]|^(lost\+found|\$RECYCLE\.BIN|Thumbs\.db)$/.test(name);
const link = (path: string) => `/files?path=${encodeURIComponent(path)}`;

export function Files() {
  const [params] = useSearchParams();
  const path = params.get("path");
  return path ? <Browser key={path} path={path} /> : <Roots />;
}

function Roots() {
  const { data, error, refetch } = useRoots();
  if (error) return <Failure error={error} retry={() => void refetch()} />;
  if (!data) return <Spinner />;
  return (
    <>
      <PageHeader title="Files">
        <Link to="/trash" className={linkButton}>
          <Trash2 className="size-4" /> Trash
        </Link>
      </PageHeader>
      {data.length === 0 && (
        <Empty icon={HardDrive} title="No media folders available">
          Set MEDIA_ROOTS to the folders this server may manage, check that they are mounted, and restart it.
        </Empty>
      )}
      <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
        {data.map((r) => (
          <Link key={r.path} to={link(r.path)} className="min-w-0 rounded-3xl bg-panel p-6 transition-colors hover:bg-ink/10">
            <div className="flex items-center gap-3">
              <span className="flex size-10 shrink-0 items-center justify-center rounded-full bg-raised text-soft">
                <HardDrive className="size-5" />
              </span>
              <span className="min-w-0">
                <span className="block truncate text-[15px]">{r.name}</span>
                <span className="block truncate text-xs text-faint">{r.path}</span>
              </span>
            </div>
            {r.total !== null && r.free !== null && (
              <>
                <ProgressBar value={1 - r.free / r.total} className="mt-4 mb-2" />
                <span className="text-xs text-faint">
                  {bytes(r.free)} free of {bytes(r.total)}
                  {!r.writable && " · read-only"}
                </span>
              </>
            )}
          </Link>
        ))}
      </div>
    </>
  );
}

type SortKey = "name" | "size" | "modified";

function Browser({ path }: { path: string }) {
  const { data, error, refetch } = useListing(path);
  const roots = useRoots();
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const anchor = useRef(0);
  const [sort, setSort] = useState<{ key: SortKey; desc: boolean }>({ key: "name", desc: false });
  const [editing, setEditing] = useState<string | null>(null);
  const [transfer, setTransfer] = useState<{ paths: string[]; move: boolean } | null>(null);
  const [dropping, setDropping] = useState(false);
  const [hidden, setHidden] = useState(false);
  const fileInput = useRef<HTMLInputElement>(null);
  const folderInput = useRef<HTMLInputElement>(null);

  const entries = useMemo(() => {
    const list = (data?.entries ?? []).filter((e) => hidden || !system(e.name));
    const names = new Intl.Collator(undefined, { numeric: true, sensitivity: "base" });
    const by: Record<SortKey, (a: FsEntry, b: FsEntry) => number> = {
      name: (a, b) => names.compare(a.name, b.name),
      size: (a, b) => a.size - b.size,
      modified: (a, b) => (a.modified ?? 0) - (b.modified ?? 0),
    };
    list.sort((a, b) => Number(b.is_dir) - Number(a.is_dir) || by[sort.key](a, b) * (sort.desc ? -1 : 1));
    return list;
  }, [data, sort, hidden]);
  // Forget selected entries that no longer exist.
  useEffect(() => {
    if (data) setSelected((s) => new Set(entries.filter((e) => s.has(e.path)).map((e) => e.path)));
  }, [data, entries]);

  const root = roots.data?.find((r) => path === r.path || path.startsWith(`${r.path}/`));
  const writable = root?.writable ?? false;
  const skipped = (data?.entries.length ?? 0) - entries.length;
  const crumbs = root
    ? path
        .slice(root.path.length)
        .split("/")
        .filter(Boolean)
        .map((name, i, all) => ({ name, path: `${root.path}/${all.slice(0, i + 1).join("/")}` }))
    : [];

  const click = (e: React.MouseEvent, i: number) => {
    const p = entries[i].path;
    if (e.shiftKey) {
      const [a, b] = [Math.min(anchor.current, i), Math.max(anchor.current, i)];
      setSelected((s) => new Set([...s, ...entries.slice(a, b + 1).map((x) => x.path)]));
    } else {
      setSelected((s) => {
        const next = new Set(s);
        if (!next.delete(p)) next.add(p);
        return next;
      });
      anchor.current = i;
    }
  };

  const mkdir = async () => {
    const name = await prompt({ title: "New folder", label: "Name", action: "Create" });
    if (name && (await attempt(() => api.post("/fs/mkdir", { dir: path, name })))) void refresh();
  };
  const rename = async (e: FsEntry) => {
    const name = await prompt({ title: `Rename ${e.is_dir ? "folder" : "file"}`, label: "Name", value: e.name, action: "Rename" });
    if (name && name !== e.name && (await attempt(() => api.post("/fs/rename", { path: e.path, name })))) void refresh();
  };
  const remove = async (paths: string[]) => {
    const names = paths.map((p) => p.split("/").pop());
    const folders = entries.some((e) => e.is_dir && paths.includes(e.path));
    const yes = await confirm({
      title: paths.length === 1 ? `Delete “${names[0]}”?` : `Delete ${count(paths.length, "item")}?`,
      body:
        (paths.length > 1 ? `${names.slice(0, 5).join("\n")}${names.length > 5 ? `\n… and ${names.length - 5} more` : ""}\n\n` : "") +
        `${folders ? "Folders go with everything inside them. " : ""}You can recover them from the trash for 30 days.`,
      action: "Move to trash",
      danger: true,
    });
    if (yes) await attempt(() => api.post("/fs/delete", { paths }));
  };
  const get = (paths: string[]) => {
    const only = paths.length === 1 ? entries.find((e) => e.path === paths[0]) : undefined;
    if (only && !only.is_dir) download(fsDownload(only.path));
    else void attempt(() => downloadZip({ paths }));
  };
  const pickFiles = (input: HTMLInputElement) => {
    uploads.add(path, [...(input.files ?? [])].map((file) => ({ file, name: file.webkitRelativePath || file.name })));
    input.value = "";
  };

  const header = (key: SortKey, text: string, className: string) => (
    <button
      type="button"
      onClick={() => setSort((s) => ({ key, desc: s.key === key ? !s.desc : key !== "name" }))}
      className={cx("flex items-center gap-1 hover:text-ink", className)}
    >
      {text}
      {sort.key === key && (sort.desc ? <ArrowDown size={12} /> : <ArrowUp size={12} />)}
    </button>
  );

  const chosen = [...selected];
  return (
    <div
      className="min-h-full"
      onDragEnter={(e) => writable && e.dataTransfer.types.includes("Files") && setDropping(true)}
      onDragOver={(e) => e.dataTransfer.types.includes("Files") && e.preventDefault()}
      onDragLeave={(e) => !e.currentTarget.contains(e.relatedTarget as Node | null) && setDropping(false)}
      onDrop={(e) => {
        e.preventDefault();
        setDropping(false);
        if (writable) void attempt(async () => uploads.add(path, await droppedFiles(e.dataTransfer)));
      }}
    >
      {dropping && (
        <div className="pointer-events-none fixed inset-4 z-30 flex items-center justify-center display rounded-2xl border-2 border-dashed border-accent bg-bg/90 text-xl">
          Drop to upload to {path.split("/").pop()}
        </div>
      )}
      <nav aria-label="Path" className="display mb-4 flex flex-wrap items-center gap-x-1.5 gap-y-1 text-lg text-faint">
        <Link to="/files" className="hover:text-ink">
          Files
        </Link>
        {root && [{ name: root.name, path: root.path }, ...crumbs].map((c, i, all) => (
          <span key={c.path} className="flex min-w-0 items-center gap-1">
            <ChevronRight size={16} className="shrink-0 text-faint" />
            <Link to={link(c.path)} className={cx("truncate leading-tight hover:text-ink", i === all.length - 1 && "text-ink")}>
              {c.name}
            </Link>
          </span>
        ))}
      </nav>
      <div className="sticky top-(--header) z-10 -mx-2 mb-1 bg-bg px-2 pt-2">
        <div className="flex min-h-11 flex-wrap items-center gap-2 pb-2">
          {selected.size > 0 ? (
            <>
              <IconButton icon={X} label="Clear selection" onClick={() => setSelected(new Set())} />
              <span className="mr-2 text-sm">{count(selected.size, "item")}</span>
              <Button variant="ghost" icon={Download} onClick={() => get(chosen)}>
                Download
              </Button>
              {writable && (
                <Button variant="ghost" icon={FolderInput} onClick={() => setTransfer({ paths: chosen, move: true })}>
                  Move
                </Button>
              )}
              <Button variant="ghost" icon={Copy} onClick={() => setTransfer({ paths: chosen, move: false })}>
                Copy
              </Button>
              {writable && (
                <Button variant="danger" icon={Trash2} onClick={() => void remove(chosen)}>
                  Delete
                </Button>
              )}
            </>
          ) : !writable ? (
            root && (
              <p className="flex items-center gap-2 text-sm text-faint">
                <Lock size={15} /> Read-only: the server can't change these files.
              </p>
            )
          ) : (
            <>
              <Button variant="primary" icon={Upload} onClick={() => fileInput.current?.click()}>
                Upload files
              </Button>
              <Button icon={FolderUp} onClick={() => folderInput.current?.click()}>
                Upload folder
              </Button>
              <Button icon={FolderPlus} onClick={() => void mkdir()}>
                New folder
              </Button>
              <input ref={fileInput} type="file" multiple hidden onChange={(e) => pickFiles(e.target)} />
              <input
                ref={(el) => {
                  folderInput.current = el;
                  el?.setAttribute("webkitdirectory", "");
                }}
                type="file"
                hidden
                onChange={(e) => pickFiles(e.target)}
              />
            </>
          )}
          {selected.size === 0 && (hidden || skipped > 0) && (
            <Button variant="ghost" icon={hidden ? EyeOff : Eye} className="ml-auto" onClick={() => setHidden(!hidden)}>
              {hidden ? "Hide system files" : `Show ${count(skipped, "system file")}`}
            </Button>
          )}
        </div>
        {entries.length > 0 && (
          <div className="flex items-center gap-3 border-b border-line px-2 py-2 text-xs text-faint">
            <button
              type="button"
              role="checkbox"
              aria-label="Select all"
              aria-checked={selected.size === entries.length}
              onClick={() => setSelected(selected.size === entries.length ? new Set() : new Set(entries.map((e) => e.path)))}
              className={cx("flex size-5 items-center justify-center rounded-md border-2 border-line", selected.size === entries.length && "bg-accent text-accent-ink")}
            >
              {selected.size === entries.length && <Check size={13} strokeWidth={3} />}
            </button>
            {header("name", "Name", "flex-1")}
            {header("size", "Size", "w-20 justify-end")}
            {header("modified", "Modified", "hidden w-44 justify-end md:flex")}
            <span className="w-9" />
          </div>
        )}
      </div>
      {error ? (
        <Failure error={error} retry={() => void refetch()} />
      ) : !data ? (
        <Spinner />
      ) : entries.length === 0 ? (
        <Empty icon={Folder} title="This folder is empty">
          {writable && "Drop files or folders here to upload them."}
        </Empty>
      ) : (
        <VirtualList
          items={entries}
          rowHeight={44}
          itemKey={(e) => e.path}
          render={(e, i) => {
            const Icon = ICONS[e.kind] ?? FileIcon;
            const on = selected.has(e.path);
            return (
              <div className={cx("flex h-11 items-center gap-3 rounded-xl px-2 text-sm hover:bg-panel", on && "bg-tint/60 hover:bg-tint/60")}>
                <button
                  type="button"
                  role="checkbox"
                  aria-checked={on}
                  aria-label={`Select ${e.name}`}
                  onClick={(ev) => click(ev, i)}
                  className={cx("flex size-5 shrink-0 items-center justify-center rounded-md border-2 border-line", on && "border-accent bg-accent text-accent-ink")}
                >
                  {on && <Check size={13} strokeWidth={3} />}
                </button>
                {e.is_dir ? (
                  <Link to={link(e.path)} className="flex min-w-0 flex-1 items-center gap-3 self-stretch">
                    <Icon className="size-5 shrink-0 text-accent/80" strokeWidth={1.6} />
                    <span className="truncate">{e.name}</span>
                  </Link>
                ) : (
                  <button type="button" onClick={(ev) => click(ev, i)} className="flex min-w-0 flex-1 items-center gap-3 self-stretch text-left">
                    <Icon className="size-5 shrink-0 text-faint" strokeWidth={1.6} />
                    <span className="truncate" title={e.name}>
                      {e.name}
                    </span>
                  </button>
                )}
                <span className="w-20 text-right text-xs text-faint tabular-nums">{e.is_dir ? "" : bytes(e.size)}</span>
                <span className="hidden w-44 text-right text-xs text-faint tabular-nums md:block">
                  {e.modified !== null && shortDateTime(e.modified)}
                </span>
                <Menu
                  icon={MoreHorizontal}
                  label={`Options for ${e.name}`}
                  items={[
                    { label: "Download", icon: Download, onSelect: () => get([e.path]) },
                    writable && { label: "Rename", icon: Pencil, onSelect: () => void rename(e) },
                    ["video", "audio", "photo"].includes(e.kind) && { label: "Edit details", icon: Info, onSelect: () => setEditing(e.path) },
                    writable && { label: "Move", icon: FolderInput, onSelect: () => setTransfer({ paths: [e.path], move: true }) },
                    { label: "Copy", icon: Copy, onSelect: () => setTransfer({ paths: [e.path], move: false }) },
                    writable && { label: "Delete", icon: Trash2, danger: true, onSelect: () => void remove([e.path]) },
                  ]}
                />
              </div>
            );
          }}
        />
      )}
      {editing && <DetailsEditor of={{ path: editing }} onClose={() => setEditing(null)} />}
      {transfer && (
        <FolderPicker
          title={`${transfer.move ? "Move" : "Copy"} ${count(transfer.paths.length, "item")} to…`}
          action={transfer.move ? "Move here" : "Copy here"}
          start={path}
          onClose={() => setTransfer(null)}
          onPick={async (dest) => {
            const { paths, move } = transfer;
            setTransfer(null);
            if (await attempt(() => api.post("/fs/transfer", { paths, dest, move }))) setSelected(new Set());
          }}
        />
      )}
    </div>
  );
}
