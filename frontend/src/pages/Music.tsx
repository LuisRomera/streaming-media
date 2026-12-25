import { useQuery } from "@tanstack/react-query";
import {
  ArrowDownWideNarrow,
  Disc3,
  Folder as FolderIcon,
  Heart,
  ImageUp,
  ListEnd,
  ListMusic,
  MoreHorizontal,
  Music2,
  Pencil,
  Play,
  Plus,
  Search,
  Shuffle,
  Trash2,
  User,
} from "lucide-react";
import { useRef, useState, type ReactNode } from "react";
import { Link, Outlet, useNavigate, useParams, useSearchParams } from "react-router";
import { AlbumCard, ArtistCard, COVER_HEIGHT, SectionTitle, Shelf } from "../components/cards";
import { SectionTabs } from "../components/nav";
import { VirtualGrid } from "../components/scroll";
import { AddToPlaylist, TrackList } from "../components/tracks";
import { Button, cx, Empty, Failure, Field, inputClass, Menu, Modal, PageHeader, Picture, Select, Spinner } from "../components/ui";
import { useAmbientImage } from "../lib/ambient";
import { api, artwork, queryClient } from "../lib/api";
import { count, parentFolder, runtime } from "../lib/format";
import { music } from "../lib/music";
import { usePages } from "../lib/pages";
import type { Album, Artist, Folder, Mix, MusicHistory, Playlist, Track } from "../lib/types";
import { attempt, confirm, prompt } from "../lib/ui";

export function MusicLayout() {
  return (
    <>
      <SectionTabs section="/music" />
      <Outlet />
    </>
  );
}

const NoMusic = () => (
  <Empty icon={Music2} title="No music yet">
    <p>Add a music library and it will be organised by its tags.</p>
    <Link to="/libraries" className="inline-block text-accent hover:underline">
      Manage libraries
    </Link>
  </Empty>
);

function Loaded({
  query,
  empty,
  children,
}: {
  query: { isPending: boolean; error: unknown; refetch: () => unknown; items: unknown[] };
  empty: ReactNode;
  children: ReactNode;
}) {
  if (query.error) return <Failure error={query.error} retry={() => void query.refetch()} />;
  if (query.isPending) return <Spinner />;
  return query.items.length ? children : empty;
}

export function Albums() {
  const [params, setParams] = useSearchParams();
  const sort = params.get("sort") ?? "title";
  const q = usePages<Album>(["albums", sort], "/music/albums", { sort });
  return (
    <>
      <PageHeader title="Albums">
        <Select
          label="Sort by"
          icon={ArrowDownWideNarrow}
          value={sort}
          onChange={(v) => setParams({ sort: v }, { replace: true })}
          options={[
            ["title", "Title"],
            ["added", "Recently added"],
            ["year", "Year"],
          ]}
        />
      </PageHeader>
      <Loaded query={q} empty={<NoMusic />}>
        <VirtualGrid items={q.items} minWidth={136} gap={16} height={COVER_HEIGHT} itemKey={(a) => a.id} onEnd={q.more} render={(a) => <AlbumCard item={a} />} />
      </Loaded>
    </>
  );
}

/** What has been listened to, in any device, and the playlists that come from it. */
export function ForYou() {
  const history = useQuery({ queryKey: ["music-history"], queryFn: () => api.get<MusicHistory>("/music/history"), staleTime: 0 });
  const mixes = useQuery({ queryKey: ["music-history", "mixes"], queryFn: () => api.get<Mix[]>("/music/mixes"), staleTime: 0 });
  const error = history.error ?? mixes.error;
  if (error) return <Failure error={error} retry={() => void Promise.all([history.refetch(), mixes.refetch()])} />;
  if (!history.data || !mixes.data) return <Spinner />;
  const { recent, top, albums } = history.data;
  if (!mixes.data.length) return <NoMusic />;
  return (
    <>
      <PageHeader title="For you" />
      <Shelf title="Automatic playlists" width={190}>
        {mixes.data.map((m) => (
          <MixCard key={m.id} item={m} />
        ))}
      </Shelf>
      <Shelf title="Albums you play" width={152}>
        {albums.map((a) => (
          <AlbumCard key={a.id} item={a} />
        ))}
      </Shelf>
      {recent.length === 0 ? (
        <p className="text-sm text-soft">Play something and it will show up here, in every device you use.</p>
      ) : (
        <div className="grid gap-x-8 gap-y-6 xl:grid-cols-2">
          <TopTracks title="Recently played" to="/music/mix/recent" tracks={recent} />
          <TopTracks title="Most played this month" to="/music/mix/month" tracks={top} />
        </div>
      )}
    </>
  );
}

function TopTracks({ title, to, tracks }: { title: string; to: string; tracks: Track[] }) {
  if (!tracks.length) return null;
  return (
    <section className="min-w-0">
      <SectionTitle title={title} to={to} />
      <TrackList tracks={tracks.slice(0, 10)} brief />
    </section>
  );
}

/** Name of each automatic playlist, over the cover of its first track. */
function MixCard({ item }: { item: Mix }) {
  return (
    <Link to={`/music/mix/${item.id}`} className="group block">
      <div className="frame">
        <Picture src={item.cover && artwork(item.cover)} icon={ListMusic} className="aspect-square" />
        <span className="absolute inset-0 flex flex-col justify-end bg-linear-to-t from-black/85 via-black/35 to-transparent p-3 text-white sm:p-4">
          <span className="display text-[15px] text-balance sm:text-lg">{item.name}</span>
          <span className="mt-1 text-xs text-white/75">{count(item.tracks, "track")}</span>
        </span>
      </div>
    </Link>
  );
}

export function MixPage() {
  const { id } = useParams();
  const { data: m, error, refetch } = useQuery({
    queryKey: ["music-history", "mix", id],
    queryFn: () => api.get<{ name: string; tracks: Track[] }>(`/music/mixes/${id}`),
    staleTime: 0,
  });
  const [adding, setAdding] = useState(false);
  if (error) return <Failure error={error} retry={() => void refetch()} />;
  if (!m) return <Spinner />;
  const total = m.tracks.reduce((n, t) => n + t.duration_ms, 0) / 1000;
  return (
    <>
      <Hero
        image={m.tracks.find((t) => t.cover)?.cover ?? null}
        icon={ListMusic}
        title={m.name}
        detail={[count(m.tracks.length, "track"), total > 0 && runtime(total)].filter(Boolean).join(" · ")}
      >
        {m.tracks.length > 0 && <PlayButtons tracks={m.tracks} />}
        {m.tracks.length > 0 && (
          <Menu
            icon={MoreHorizontal}
            label="Playlist options"
            items={[
              { label: "Add to queue", icon: ListEnd, onSelect: () => music.enqueue(m.tracks) },
              { label: "Add to playlist", icon: Plus, onSelect: () => setAdding(true) },
            ]}
          />
        )}
      </Hero>
      {m.tracks.length === 0 ? <Empty icon={ListMusic} title="Nothing here yet" /> : <TrackList tracks={m.tracks} />}
      {adding && <AddToPlaylist tracks={m.tracks} onClose={() => setAdding(false)} />}
    </>
  );
}

export function Artists() {
  const q = usePages<Artist>(["artists"], "/music/artists", {});
  return (
    <>
      <PageHeader title="Artists" />
      <Loaded query={q} empty={<NoMusic />}>
        <VirtualGrid items={q.items} minWidth={124} gap={20} height={COVER_HEIGHT} itemKey={(a) => a.id} onEnd={q.more} render={(a) => <ArtistCard item={a} />} />
      </Loaded>
    </>
  );
}

export function Tracks() {
  const [params] = useSearchParams();
  const genre = params.get("genre") ?? undefined;
  const q = usePages<Track>(["tracks", genre], "/music/tracks", { genre }, 200);
  return (
    <>
      <PageHeader title={genre ?? "Tracks"}>{q.items.length > 0 && <PlayButtons tracks={q.items} />}</PageHeader>
      <Loaded query={q} empty={<NoMusic />}>
        <TrackList tracks={q.items} onEnd={q.more} />
      </Loaded>
    </>
  );
}

export function Genres() {
  const { data, error, refetch } = useQuery({
    queryKey: ["music-genres"],
    queryFn: () => api.get<{ name: string; tracks: number }[]>("/music/genres"),
  });
  if (error) return <Failure error={error} retry={() => void refetch()} />;
  if (!data) return <Spinner />;
  return (
    <>
      <PageHeader title="Genres" />
      {data.length === 0 && <NoMusic />}
      <div className="grid grid-cols-2 gap-2 sm:grid-cols-3 lg:grid-cols-4 xl:grid-cols-5">
        {data.map((g) => (
          <Link key={g.name} to={`/music/tracks?genre=${encodeURIComponent(g.name)}`} className="flex items-center justify-between gap-3 rounded-2xl bg-panel px-5 py-4 transition-colors hover:bg-ink/10">
            <div className="min-w-0 truncate text-sm">{g.name}</div>
            <div className="text-xs text-faint tabular-nums">{g.tracks.toLocaleString()}</div>
          </Link>
        ))}
      </div>
    </>
  );
}

export function MusicFolders() {
  const [params] = useSearchParams();
  const path = params.get("path");
  const { data, error, refetch } = useQuery({
    queryKey: ["music-folders", path],
    queryFn: () => api.get<{ folders: Folder[]; tracks: Track[] }>("/music/folders", { path }),
  });
  const { data: roots } = useQuery({
    queryKey: ["music-folders", null],
    queryFn: () => api.get<{ folders: Folder[]; tracks: Track[] }>("/music/folders"),
  });
  if (error) return <Failure error={error} retry={() => void refetch()} />;
  if (!data) return <Spinner />;
  const parent = parentFolder(path, roots?.folders);
  return (
    <>
      {path && (
        <Link
          to={parent ? `/music/folders?path=${encodeURIComponent(parent)}` : "/music/folders"}
          className="mb-1 block text-sm break-all text-faint hover:text-ink"
        >
          {parent || "Folders"}
        </Link>
      )}
      <PageHeader title={path?.split("/").pop() ?? "Folders"}>{data.tracks.length > 0 && <PlayButtons tracks={data.tracks} />}</PageHeader>
      <div className="mb-6 grid gap-2.5 sm:grid-cols-2 lg:grid-cols-3">
        {data.folders.map((f) => (
          <Link
            key={f.path}
            to={`/music/folders?path=${encodeURIComponent(f.path)}`}
            className="flex items-center gap-3 rounded-2xl bg-panel px-4 py-3 text-sm transition-colors hover:bg-ink/10"
          >
            <FolderIcon className="size-5 shrink-0 text-faint" />
            <span className="min-w-0 flex-1 truncate">{f.name}</span>
            <span className="text-xs text-faint">{f.count}</span>
          </Link>
        ))}
      </div>
      <TrackList tracks={data.tracks} />
      {!path && data.folders.length === 0 && <NoMusic />}
      {path && data.folders.length + data.tracks.length === 0 && <Empty icon={FolderIcon} title="No music in this folder" />}
    </>
  );
}

function PlayButtons({ tracks }: { tracks: Track[] }) {
  return (
    <>
      <Button variant="primary" icon={Play} onClick={() => music.play(tracks)}>
        Play
      </Button>
      <Button icon={Shuffle} onClick={() => music.play(tracks, 0, true)}>
        Shuffle
      </Button>
    </>
  );
}

function Hero({ image, round, icon, title, detail, children }: {
  image: string | null;
  round?: boolean;
  icon: typeof Disc3;
  title: string;
  detail: ReactNode;
  children: ReactNode;
}) {
  useAmbientImage(image && artwork(image));
  return (
    <header className="mt-2 mb-8 flex flex-col gap-6 sm:flex-row sm:items-end sm:gap-9 lg:mt-6">
      <Picture
        src={image && artwork(image)}
        icon={icon}
        className={cx("aspect-square w-44 shrink-0 shadow-2xl shadow-black/60 sm:w-52 lg:w-60", round ? "rounded-full" : "rounded-2xl")}
      />
      <div className="min-w-0">
        <h1 className={cx("display text-balance", title.length > 30 ? "text-3xl md:text-[36px]" : "text-[34px] md:text-[52px]")}>{title}</h1>
        <div className="mt-3 text-[15px] text-soft">{detail}</div>
        <div className="mt-6 flex flex-wrap items-center gap-2.5">{children}</div>
      </div>
    </header>
  );
}

interface AlbumData extends Album {
  mbid: string | null;
  tracks: Track[];
}

const refreshMusic = () =>
  queryClient.invalidateQueries({
    predicate: (q) => ["album", "albums", "artist", "artists", "tracks", "home", "search"].includes(String(q.queryKey[0])),
  });

export function AlbumPage() {
  const id = Number(useParams().id);
  const { data: a, error, refetch } = useQuery({ queryKey: ["album", id], queryFn: () => api.get<AlbumData>(`/music/albums/${id}`) });
  const [dialog, setDialog] = useState<"edit" | "match" | "playlist" | null>(null);
  const upload = useRef<HTMLInputElement>(null);
  if (error) return <Failure error={error} retry={() => void refetch()} />;
  if (!a) return <Spinner />;
  const total = a.tracks.reduce((n, t) => n + t.duration_ms, 0) / 1000;
  const close = () => setDialog(null);
  return (
    <>
      <Hero
        image={a.cover}
        icon={Disc3}
        title={a.title}
        detail={
          <>
            <Link to={`/music/artist/${a.artist_id}`} className="text-ink hover:text-accent">
              {a.artist}
            </Link>
            <div className="mt-1 text-sm">
              {[a.year || null, a.genre, count(a.tracks.length, "track"), total > 0 && runtime(total)].filter(Boolean).join(" · ")}
            </div>
          </>
        }
      >
        <PlayButtons tracks={a.tracks} />
        <Menu
          icon={MoreHorizontal}
          label="Album options"
          items={[
            { label: "Add to queue", icon: ListEnd, onSelect: () => music.enqueue(a.tracks) },
            { label: "Add to playlist", icon: Plus, onSelect: () => setDialog("playlist") },
            { label: "Fix match", icon: Search, onSelect: () => setDialog("match") },
            { label: "Edit details", icon: Pencil, onSelect: () => setDialog("edit") },
            { label: "Change cover", icon: ImageUp, onSelect: () => upload.current?.click() },
          ]}
        />
        <input
          ref={upload}
          type="file"
          accept="image/*"
          hidden
          onChange={(e) => {
            const f = e.target.files?.[0];
            if (f) void attempt(() => api.put(`/music/albums/${id}/cover`, f), "Cover updated").then(refreshMusic);
            e.target.value = "";
          }}
        />
      </Hero>
      <TrackList tracks={a.tracks} numbered />
      {dialog === "playlist" && <AddToPlaylist tracks={a.tracks} onClose={close} />}
      {dialog === "edit" && <EditAlbum album={a} onClose={close} />}
      {dialog === "match" && <MatchAlbum album={a} onClose={close} />}
    </>
  );
}

function EditAlbum({ album, onClose }: { album: AlbumData; onClose: () => void }) {
  const [title, setTitle] = useState(album.title);
  const [year, setYear] = useState(album.year ? String(album.year) : "");
  const [genre, setGenre] = useState(album.genre ?? "");
  const save = async () => {
    const body = { title, year: parseInt(year, 10) || null, genre };
    if (await attempt(() => api.patch(`/music/albums/${album.id}`, body), "Saved")) {
      void refreshMusic();
      onClose();
    }
  };
  return (
    <Modal
      title="Edit album"
      onClose={onClose}
      footer={
        <>
          <Button variant="ghost" onClick={onClose}>
            Cancel
          </Button>
          <Button variant="primary" disabled={!title.trim()} onClick={() => void save()}>
            Save
          </Button>
        </>
      }
    >
      <div className="space-y-4">
        <Field label="Title" value={title} onChange={(e) => setTitle(e.target.value)} />
        <Field label="Year" inputMode="numeric" value={year} onChange={(e) => setYear(e.target.value)} />
        <Field label="Genre" value={genre} onChange={(e) => setGenre(e.target.value)} />
      </div>
    </Modal>
  );
}

interface AlbumCandidate {
  mbid: string;
  title: string;
  artist: string;
  year: number | null;
  kind: string | null;
  cover_url: string;
}

function MatchAlbum({ album, onClose }: { album: AlbumData; onClose: () => void }) {
  const [artist, setArtist] = useState(album.artist);
  const [title, setTitle] = useState(album.title);
  const [search, setSearch] = useState({ artist, album: title });
  const [applying, setApplying] = useState(false);
  const { data, error, isFetching } = useQuery({
    queryKey: ["album-match", album.id, search],
    queryFn: () => api.get<AlbumCandidate[]>(`/music/albums/${album.id}/match`, search),
    enabled: search.album !== "",
  });
  const apply = async (c: AlbumCandidate) => {
    setApplying(true);
    const ok = await attempt(() => api.post(`/music/albums/${album.id}/match`, { mbid: c.mbid }), `Matched to ${c.title}`);
    setApplying(false);
    if (ok) {
      void refreshMusic();
      onClose();
    }
  };
  return (
    <Modal title="Fix match" onClose={onClose} wide>
      <form
        className="mb-4 flex flex-wrap gap-2 sm:flex-nowrap"
        onSubmit={(e) => {
          e.preventDefault();
          setSearch({ artist: artist.trim(), album: title.trim() });
        }}
      >
        <input aria-label="Artist" placeholder="Artist" value={artist} onChange={(e) => setArtist(e.target.value)} className={inputClass} />
        <input aria-label="Album" placeholder="Album" value={title} onChange={(e) => setTitle(e.target.value)} className={inputClass} />
        <Button type="submit" icon={Search} busy={isFetching}>
          Search
        </Button>
      </form>
      {error ? (
        <Failure error={error} />
      ) : (
        <ul className="min-h-48">
          {data?.map((c) => (
            <li key={c.mbid}>
              <button
                type="button"
                disabled={applying}
                onClick={() => void apply(c)}
                className="flex w-full items-center gap-4 rounded-lg p-2 text-left text-sm hover:bg-raised disabled:opacity-50"
              >
                <Picture src={c.cover_url} icon={Disc3} className="size-14 shrink-0 rounded-md" />
                <span className="min-w-0">
                  <span className="block truncate font-medium">{c.title}</span>
                  <span className="block truncate text-xs text-soft">{[c.artist, c.year, c.kind].filter(Boolean).join(" · ")}</span>
                </span>
              </button>
            </li>
          ))}
          {data?.length === 0 && <li className="py-12 text-center text-sm text-faint">No results. Try a shorter title.</li>}
        </ul>
      )}
    </Modal>
  );
}

interface ArtistData {
  id: number;
  name: string;
  bio: string | null;
  image: string | null;
  discography: { mbid: string; title: string; type: string | null; year: number | null }[];
  albums: Album[];
  tracks: Track[];
}

export function ArtistPage() {
  const id = Number(useParams().id);
  const { data: a, error, refetch } = useQuery({ queryKey: ["artist", id], queryFn: () => api.get<ArtistData>(`/music/artists/${id}`) });
  const [more, setMore] = useState(false);
  if (error) return <Failure error={error} retry={() => void refetch()} />;
  if (!a) return <Spinner />;
  const simple = (s: string) => s.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, "");
  const owned = new Set(a.albums.map((x) => simple(x.title)));
  return (
    <>
      <Hero
        image={a.image ?? a.albums.find((x) => x.cover)?.cover ?? null}
        round
        icon={User}
        title={a.name}
        detail={`${count(a.albums.length, "album")} · ${count(a.tracks.length, "track")}`}
      >
        {a.tracks.length > 0 && <PlayButtons tracks={a.tracks} />}
      </Hero>
      {a.bio && (
        <div className="mb-7 max-w-3xl text-sm leading-relaxed text-soft">
          <p className={cx(!more && "line-clamp-4")}>{a.bio}</p>
          {a.bio.length > 350 && (
            <button type="button" className="mt-1 text-accent" onClick={() => setMore(!more)}>
              {more ? "Show less" : "Read more"}
            </button>
          )}
        </div>
      )}
      <SectionTitle title="Albums" />
      <VirtualGrid items={a.albums} minWidth={136} gap={16} height={COVER_HEIGHT} itemKey={(x) => x.id} render={(x) => <AlbumCard item={x} showYear />} />
      <div className="mt-8">
        <SectionTitle title="Tracks" />
      </div>
      <TrackList tracks={a.tracks} />
      {a.discography.length > 0 && (
        <section className="mt-10">
          <SectionTitle title="Discography" />
          <ul className="grid gap-x-8 text-sm sm:grid-cols-2 lg:grid-cols-3">
            {a.discography.map((d) => (
              <li key={d.mbid} className={cx("flex gap-3 py-1", !owned.has(simple(d.title)) && "text-faint")}>
                <span className="w-10 shrink-0 text-faint tabular-nums">{d.year ?? "–"}</span>
                <span className="min-w-0 flex-1 truncate">{d.title}</span>
                {d.type === "EP" && <span className="text-xs text-faint">EP</span>}
              </li>
            ))}
          </ul>
        </section>
      )}
    </>
  );
}

const refreshPlaylists = () =>
  queryClient.invalidateQueries({ predicate: (q) => ["playlists", "playlist", "favorites"].includes(String(q.queryKey[0])) });

export function Playlists() {
  const { data, error, refetch } = useQuery({ queryKey: ["playlists"], queryFn: () => api.get<Playlist[]>("/music/playlists") });
  const navigate = useNavigate();
  const create = async () => {
    const name = await prompt({ title: "New playlist", label: "Name", action: "Create" });
    if (!name) return;
    await attempt(async () => {
      const { id } = await api.post<{ id: number }>("/music/playlists", { name });
      void refreshPlaylists();
      void navigate(`/music/playlist/${id}`);
    });
  };
  return (
    <>
      <PageHeader title="Playlists">
        <Button icon={Plus} onClick={() => void create()}>
          New playlist
        </Button>
      </PageHeader>
      {error ? (
        <Failure error={error} retry={() => void refetch()} />
      ) : !data ? (
        <Spinner />
      ) : data.length === 0 ? (
        <Empty icon={ListMusic} title="No playlists yet">
          Create one here, or add tracks from any album.
        </Empty>
      ) : (
        <VirtualGrid
          items={data}
          minWidth={136} gap={16}
          height={COVER_HEIGHT}
          itemKey={(p) => p.id}
          render={(p) => (
            <Link to={`/music/playlist/${p.id}`} className="group block">
              <div className="frame">
                <Picture src={p.cover && artwork(p.cover)} icon={p.favorites ? Heart : ListMusic} className="aspect-square" />
              </div>
              <div className="truncate pt-2.5 text-sm font-medium">{p.name}</div>
              <div className="text-[13px] text-faint">{count(p.tracks, "track")}</div>
            </Link>
          )}
        />
      )}
    </>
  );
}

export function PlaylistPage() {
  const id = Number(useParams().id);
  const navigate = useNavigate();
  const key = ["playlist", id];
  const { data: p, error, refetch } = useQuery({
    queryKey: key,
    queryFn: () => api.get<{ id: number; name: string; tracks: Track[] }>(`/music/playlists/${id}`),
  });
  if (error) return <Failure error={error} retry={() => void refetch()} />;
  if (!p) return <Spinner />;
  const save = async (tracks: Track[]) => {
    queryClient.setQueryData(key, { ...p, tracks });
    const ok = await attempt(() => api.put(`/music/playlists/${id}/items`, { tracks: tracks.map((t) => t.id) }));
    if (!ok) queryClient.setQueryData(key, p);
    void queryClient.invalidateQueries({ queryKey: ["playlists"] });
    void queryClient.invalidateQueries({ queryKey: ["favorites"] });
  };
  const rename = async () => {
    const name = await prompt({ title: "Rename playlist", label: "Name", value: p.name, action: "Rename" });
    if (name && (await attempt(() => api.patch(`/music/playlists/${id}`, { name })))) void refreshPlaylists();
  };
  const remove = async () => {
    const yes = await confirm({ title: `Delete “${p.name}”?`, body: "The tracks stay in your library.", action: "Delete playlist", danger: true });
    if (yes && (await attempt(() => api.delete(`/music/playlists/${id}`), "Playlist deleted"))) {
      void navigate("/music/playlists");
      void refreshPlaylists();
    }
  };
  const total = p.tracks.reduce((n, t) => n + t.duration_ms, 0) / 1000;
  return (
    <>
      <Hero
        image={p.tracks.find((t) => t.cover)?.cover ?? null}
        icon={ListMusic}
        title={p.name}
        detail={[count(p.tracks.length, "track"), total > 0 && runtime(total)].filter(Boolean).join(" · ")}
      >
        {p.tracks.length > 0 && <PlayButtons tracks={p.tracks} />}
        <Menu
          icon={MoreHorizontal}
          label="Playlist options"
          items={[
            { label: "Add to queue", icon: ListEnd, onSelect: () => music.enqueue(p.tracks) },
            { label: "Rename", icon: Pencil, onSelect: () => void rename() },
            { label: "Delete playlist", icon: Trash2, danger: true, onSelect: () => void remove() },
          ]}
        />
      </Hero>
      {p.tracks.length === 0 ? (
        <Empty icon={ListMusic} title="This playlist is empty">
          Use the heart of a track, or “Add to playlist” in its menu.
        </Empty>
      ) : (
        <TrackList
          tracks={p.tracks}
          onRemove={(i) => void save(p.tracks.toSpliced(i, 1))}
          onMove={(from, to) => {
            const tracks = [...p.tracks];
            tracks.splice(to, 0, ...tracks.splice(from, 1));
            void save(tracks);
          }}
        />
      )}
    </>
  );
}
