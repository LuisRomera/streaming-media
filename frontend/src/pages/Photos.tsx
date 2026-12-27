import { useQuery } from "@tanstack/react-query";
import { CalendarOff, FolderOpen, Heart, Image, Images, MoreHorizontal, Pencil, Plus, Share2, Trash2, X } from "lucide-react";
import { useState, type ReactNode } from "react";
import { Link, useNavigate, useParams, useSearchParams } from "react-router";
import { SectionTabs, useUndated } from "../components/nav";
import { createAlbum, PhotoGrid, usePhotoAlbums } from "../components/PhotoGrid";
import { ShareAlbum } from "../components/ShareAlbum";
import { VirtualGrid } from "../components/scroll";
import { UploadButton } from "../components/UploadDialog";
import { Button, Empty, Failure, IconButton, inputClass, Menu, Modal, PageHeader, Picture, Spinner } from "../components/ui";
import { api, queryClient, thumb } from "../lib/api";
import { count, parentFolder, shortDate } from "../lib/format";
import type { Folder, UndatedPhotos } from "../lib/types";
import { attempt, confirm, prompt } from "../lib/ui";

const PhotoTabs = () => <SectionTabs section="/photos" />;

const NoLibrary = ({ children }: { children?: ReactNode }) => (
  <Empty icon={Image} title="No photos yet">
    <p>{children ?? "Add a photo library and its pictures will appear here, ordered by capture date."}</p>
    <Link to="/libraries" className="inline-block text-accent hover:underline">
      Manage libraries
    </Link>
  </Empty>
);

/** Opens the editor of the dates that mean nothing, such as the day of a bulk copy. */
function UndatedButton() {
  const { data } = useUndated();
  const [open, setOpen] = useState(false);
  return (
    <>
      <Button compact icon={CalendarOff} disabled={!data} onClick={() => setOpen(true)}>
        Ignored dates
      </Button>
      {open && data && <UndatedEditor saved={data} onClose={() => setOpen(false)} />}
    </>
  );
}

function UndatedEditor({ saved, onClose }: { saved: UndatedPhotos; onClose: () => void }) {
  const [rules, setRules] = useState<{ from: string; to: string; photos?: number }[]>(saved.rules);
  const [hidden, setHidden] = useState(saved.hidden);
  const [from, setFrom] = useState("");
  const [to, setTo] = useState("");
  const [busy, setBusy] = useState(false);
  const wrong = to !== "" && to < from;
  // A date that was filled in but not added is meant to be saved too.
  const pending = from && !wrong ? { from, to: to || from } : null;
  const all =
    pending && !rules.some((r) => r.from === pending.from && r.to === pending.to) ? [...rules, pending] : rules;
  const add = () => {
    setRules(all);
    setFrom("");
    setTo("");
  };
  const save = async () => {
    setBusy(true);
    const body = { hidden, rules: all.map((r) => ({ from: r.from, to: r.to })) };
    const ok = await attempt(() => api.put("/photos/undated", body), "Saved");
    setBusy(false);
    if (!ok) return;
    onClose();
    void queryClient.invalidateQueries({
      predicate: (q) => ["photos", "photo", "photo-albums", "home", "search"].includes(String(q.queryKey[0])),
    });
  };
  return (
    <Modal
      title="Ignored dates"
      onClose={onClose}
      footer={
        <>
          <Button variant="ghost" onClick={onClose}>
            Cancel
          </Button>
          <Button variant="primary" busy={busy} disabled={wrong} onClick={() => void save()}>
            Save
          </Button>
        </>
      }
    >
      <p className="mb-5 text-sm text-soft">
        Photos with these dates are shown as “No date”. Useful when a copy or a wrong camera clock gave many photos the same day.
        The files are not changed.
      </p>
      <ul className="mb-3 space-y-1">
        {rules.map((r) => (
          <li key={`${r.from} ${r.to}`} className="flex items-center gap-3 rounded-xl bg-bg py-1 pr-1 pl-3 text-sm">
            <span className="min-w-0 flex-1">{r.from === r.to ? shortDate(r.from) : `${shortDate(r.from)} – ${shortDate(r.to)}`}</span>
            {r.photos !== undefined && <span className="text-xs text-faint">{count(r.photos, "item")}</span>}
            <IconButton icon={X} size={16} label={`Remove ${shortDate(r.from)}`} onClick={() => setRules(rules.filter((x) => x !== r))} />
          </li>
        ))}
      </ul>
      <div className="flex flex-wrap items-end gap-3">
        <label className="min-w-32 flex-1 text-sm">
          <span className="mb-1.5 block text-soft">Date</span>
          <input type="date" min="1800-01-01" max="9999-12-31" value={from} onChange={(e) => setFrom(e.target.value)} className={inputClass} />
        </label>
        <label className="min-w-32 flex-1 text-sm">
          <span className="mb-1.5 block text-soft">Until (optional)</span>
          <input type="date" min={from || "1800-01-01"} max="9999-12-31" value={to} onChange={(e) => setTo(e.target.value)} className={inputClass} />
        </label>
        <Button icon={Plus} disabled={!pending} onClick={add}>
          Add
        </Button>
      </div>
      {wrong && (
        <p role="alert" className="mt-2 text-sm text-danger">
          The end is before the start.
        </p>
      )}
      <fieldset className="mt-6 space-y-2 text-sm">
        <legend className="mb-2 text-soft">In the timeline</legend>
        {(
          [
            [false, "Show them at the end, under “No date”"],
            [true, "Don't show them; they stay in the “No date” tab, folders and albums"],
          ] as const
        ).map(([value, text]) => (
          <label key={text} className="flex items-start gap-2.5">
            <input type="radio" name="undated" checked={hidden === value} onChange={() => setHidden(value)} className="mt-1 accent-accent" />
            {text}
          </label>
        ))}
      </fieldset>
    </Modal>
  );
}

export function Timeline() {
  return (
    <>
      <PhotoTabs />
      <PhotoGrid filter={{}} title="Photos" actions={<><UndatedButton /><UploadButton kind="photos" /></>} empty={<NoLibrary />} />
    </>
  );
}

export function Undated() {
  return (
    <>
      <PhotoTabs />
      <PhotoGrid
        filter={{ undated: true }}
        title="No date"
        actions={<UndatedButton />}
        empty={<Empty icon={CalendarOff} title="All photos have a date">Choose which dates to ignore with the button above.</Empty>}
      />
    </>
  );
}

export function Favorites() {
  return (
    <>
      <PhotoTabs />
      <PhotoGrid
        filter={{ favorite: true }}
        title="Favorites"
        empty={<Empty icon={Heart} title="No favorites yet">Use the heart on a photo to keep it here.</Empty>}
      />
    </>
  );
}

export function Albums() {
  const { data, error, refetch } = usePhotoAlbums();
  const navigate = useNavigate();
  const create = async () => {
    const id = await createAlbum();
    if (id !== null) void navigate(`/photos/albums/${id}`);
  };
  return (
    <>
      <PhotoTabs />
      <PageHeader title="Albums">
        <Button icon={Plus} onClick={() => void create()}>
          New album
        </Button>
      </PageHeader>
      {error ? (
        <Failure error={error} retry={() => void refetch()} />
      ) : !data ? (
        <Spinner />
      ) : data.length === 0 ? (
        <Empty icon={Images} title="No albums yet">
          Create one here, or select photos in the timeline and add them to an album.
        </Empty>
      ) : (
        <VirtualGrid
          items={data}
          minWidth={160}
          gap={16}
          height={(w) => w + 50}
          itemKey={(a) => a.id}
          render={(a) => (
            <Link to={`/photos/albums/${a.id}`} className="block">
              <Picture src={a.cover ? thumb(a.cover, "md") : null} icon={Images} className="aspect-square rounded-lg" />
              <div className="truncate pt-2 text-[13px]">{a.name}</div>
              <div className="truncate text-xs text-faint">
                {count(a.count, "item")}
                {a.start && ` · ${shortDate(a.start.slice(0, 10))}`}
              </div>
            </Link>
          )}
        />
      )}
    </>
  );
}

export function PhotoAlbumPage() {
  const id = Number(useParams().id);
  const { data } = usePhotoAlbums();
  const navigate = useNavigate();
  const [sharing, setSharing] = useState(false);
  const album = data?.find((a) => a.id === id);
  if (data && !album) return <Empty icon={Images} title="This album doesn't exist" />;
  if (!album) return <Spinner />;
  const refresh = () => queryClient.invalidateQueries({ queryKey: ["photo-albums"] });
  const rename = async () => {
    const name = await prompt({ title: "Rename album", label: "Name", value: album.name, action: "Rename" });
    if (name && (await attempt(() => api.patch(`/photos/albums/${id}`, { name })))) void refresh();
  };
  const remove = async () => {
    const yes = await confirm({
      title: `Delete “${album.name}”?`,
      body: "Only the album is deleted. The photos stay in your library.",
      action: "Delete album",
      danger: true,
    });
    if (yes && (await attempt(() => api.delete(`/photos/albums/${id}`), "Album deleted"))) {
      void navigate("/photos/albums");
      void refresh();
    }
  };
  return (
    <>
      <PhotoTabs />
      <PhotoGrid
        filter={{ album: id }}
        album={album}
        title={album.name}
        empty={
          <Empty icon={Images} title="This album is empty">
            Select photos in the timeline and choose “Add to album”.
          </Empty>
        }
        actions={
          <Menu
            icon={MoreHorizontal}
            label="Album options"
            items={[
              { label: "Share with a link", icon: Share2, onSelect: () => setSharing(true) },
              { label: "Rename", icon: Pencil, onSelect: () => void rename() },
              { label: "Delete album", icon: Trash2, danger: true, onSelect: () => void remove() },
            ]}
          />
        }
      />
      {sharing && <ShareAlbum album={album} onClose={() => setSharing(false)} />}
    </>
  );
}

export function Folders() {
  const [params] = useSearchParams();
  const path = params.get("path");
  const { data, error, refetch } = useQuery({
    queryKey: ["photo-folders", path],
    queryFn: () => api.get<Folder[]>("/photos/folders", { path }),
  });
  const { data: roots } = useQuery({
    queryKey: ["photo-folders", null],
    queryFn: () => api.get<Folder[]>("/photos/folders"),
  });
  const parent = parentFolder(path, roots);
  const folders = data && data.length > 0 && (
    <div className="mb-6 grid grid-cols-2 gap-3 sm:grid-cols-3 lg:grid-cols-5">
      {data.map((f) => (
        <Link
          key={f.path}
          to={`/photos/folders?path=${encodeURIComponent(f.path)}`}
          className="flex items-center gap-3 rounded-2xl bg-panel p-2 transition-colors hover:bg-ink/10"
        >
          <Picture src={f.cover ? thumb(f.cover, "sm") : null} icon={FolderOpen} className="size-11 shrink-0 rounded-md" />
          <span className="min-w-0">
            <span className="block truncate text-[13px]">{f.name}</span>
            <span className="text-xs text-faint">{f.count.toLocaleString()}</span>
          </span>
        </Link>
      ))}
    </div>
  );
  return (
    <>
      <PhotoTabs />
      {error ? (
        <Failure error={error} retry={() => void refetch()} />
      ) : !data ? (
        <Spinner />
      ) : path === null ? (
        <>
          <PageHeader title="Folders" />
          {folders || <NoLibrary />}
        </>
      ) : (
        <>
          <Link
            to={parent ? `/photos/folders?path=${encodeURIComponent(parent)}` : "/photos/folders"}
            className="mb-1 block text-sm break-all text-faint hover:text-ink"
          >
            {parent || "Folders"}
          </Link>
          <PhotoGrid
            key={path}
            filter={{ dir: path }}
            title={path.split("/").pop()}
            above={folders}
            empty={
              !folders && (
                <Empty icon={FolderOpen} title="No photos in this folder">
                  <Link to="/photos/folders" className="text-accent hover:underline">
                    All folders
                  </Link>
                </Empty>
              )
            }
          />
        </>
      )}
    </>
  );
}
