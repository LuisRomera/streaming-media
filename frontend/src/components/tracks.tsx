import { useQuery } from "@tanstack/react-query";
import { Heart, HeartOff, ListEnd, ListMusic, ListStart, MoreHorizontal, Music2, Pause, Pencil, Play, Plus, User, Disc3, Trash2 } from "lucide-react";
import { useState } from "react";
import { Link, useNavigate } from "react-router";
import { api, artwork, queryClient } from "../lib/api";
import { clock, count } from "../lib/format";
import { currentTrack, music, useMusic } from "../lib/music";
import type { Playlist, Track } from "../lib/types";
import { attempt, prompt } from "../lib/ui";
import { DetailsEditor } from "./DetailsEditor";
import { FavoriteButton, setFavorite, useFavorites } from "./FavoriteButton";
import { VirtualList } from "./scroll";
import { cx, IconButton, Menu, Modal, Picture, Spinner } from "./ui";

export function AddToPlaylist({ tracks, onClose }: { tracks: Track[]; onClose: () => void }) {
  const { data } = useQuery({ queryKey: ["playlists"], queryFn: () => api.get<Playlist[]>("/music/playlists") });
  const add = async (id: number, name: string) => {
    onClose();
    await attempt(
      () => api.post(`/music/playlists/${id}/items`, { tracks: tracks.map((t) => t.id) }),
      `Added to ${name}`,
    );
    for (const queryKey of [["playlists"], ["playlist", id], ["favorites"]]) void queryClient.invalidateQueries({ queryKey });
  };
  const create = async () => {
    const name = await prompt({ title: "New playlist", label: "Name", action: "Create" });
    if (!name) return;
    await attempt(async () => {
      const { id } = await api.post<{ id: number }>("/music/playlists", { name });
      await add(id, name);
    });
  };
  return (
    <Modal title={`Add ${count(tracks.length, "track")} to a playlist`} onClose={onClose}>
      <button type="button" onClick={create} className="flex w-full items-center gap-3 rounded-xl p-2 text-sm hover:bg-raised">
        <span className="flex size-10 items-center justify-center rounded-md bg-raised text-accent">
          <Plus size={18} />
        </span>
        New playlist
      </button>
      {!data ? (
        <Spinner className="py-6" />
      ) : (
        data.map((p) => (
          <button
            key={p.id}
            type="button"
            onClick={() => void add(p.id, p.name)}
            className="flex w-full items-center gap-3 rounded-xl p-2 text-left text-sm hover:bg-raised"
          >
            <Picture src={p.cover && artwork(p.cover)} icon={p.favorites ? Heart : ListMusic} className="size-10 rounded-md" />
            <span className="min-w-0 flex-1 truncate">{p.name}</span>
            <span className="text-faint">{p.tracks}</span>
          </button>
        ))
      )}
    </Modal>
  );
}

interface Props {
  tracks: Track[];
  /** Show track numbers instead of covers (inside an album). */
  numbered?: boolean;
  /** Without the column of the album. */
  brief?: boolean;
  onEnd?: () => void;
  onRemove?: (index: number) => void;
  onMove?: (from: number, to: number) => void;
}

/** Virtualised track list; clicking a row plays the list from there. */
export function TrackList({ tracks, numbered, brief, onEnd, onRemove, onMove }: Props) {
  const playingId = useMusic((s) => currentTrack(s)?.id);
  const playing = useMusic((s) => s.playing);
  const favorites = useFavorites();
  const navigate = useNavigate();
  const [adding, setAdding] = useState<Track | null>(null);
  const [editing, setEditing] = useState<Track | null>(null);
  const [drag, setDrag] = useState<{ from: number; over: number } | null>(null);
  return (
    <>
      <VirtualList
        items={tracks}
        rowHeight={50}
        itemKey={(t, i) => `${t.id}-${i}`}
        onEnd={onEnd}
        render={(t, i) => {
          const current = t.id === playingId;
          const favorite = favorites?.has(t.id) ?? false;
          const start = () => (current ? music.toggle() : music.play(tracks, i));
          return (
            <div
              className={cx(
                "group flex h-12 items-center gap-3 rounded-lg px-2 hover:bg-panel",
                drag?.over === i && "ring-1 ring-accent",
              )}
              onDoubleClick={start}
              draggable={!!onMove}
              onDragStart={() => setDrag({ from: i, over: i })}
              onDragOver={(e) => {
                if (!drag) return;
                e.preventDefault();
                if (drag.over !== i) setDrag({ ...drag, over: i });
              }}
              onDrop={() => drag && onMove?.(drag.from, i)}
              onDragEnd={() => setDrag(null)}
            >
              <button
                type="button"
                onClick={start}
                aria-label={`${current && playing ? "Pause" : "Play"} ${t.title}`}
                className="relative size-9 shrink-0"
              >
                {numbered ? (
                  <span className={cx("flex size-full items-center justify-center text-sm text-faint group-hover:invisible", current && "invisible")}>
                    {t.track_no || i + 1}
                  </span>
                ) : (
                  <Picture src={t.cover && artwork(t.cover)} icon={Music2} className="size-full rounded-lg" />
                )}
                <span
                  className={cx(
                    "absolute inset-0 flex items-center justify-center rounded-lg opacity-0 group-hover:opacity-100",
                    !numbered && "bg-black/55",
                    current && "text-accent opacity-100",
                  )}
                >
                  {current && playing ? <Pause size={16} fill="currentColor" /> : <Play size={16} fill="currentColor" />}
                </span>
              </button>
              <div className="min-w-0 flex-1">
                <div className={cx("truncate text-sm", current && "text-accent")}>{t.title}</div>
                <Link to={`/music/artist/${t.artist_id}`} className="block truncate text-xs text-faint hover:text-ink">
                  {t.artist}
                </Link>
              </div>
              {!numbered && !brief && (
                <Link
                  to={`/music/album/${t.album_id}`}
                  className="hidden w-1/3 truncate text-sm text-faint hover:text-ink md:block"
                >
                  {t.album}
                </Link>
              )}
              <FavoriteButton track={t} size={16} className="-mx-2" quiet />
              <span className={cx("text-xs text-faint tabular-nums", onRemove && "max-sm:hidden")}>{clock(t.duration_ms / 1000)}</span>
              {onRemove && (
                <IconButton icon={Trash2} label={`Remove ${t.title}`} size={16} onClick={() => onRemove(i)} />
              )}
              <Menu
                icon={MoreHorizontal}
                label={`Options for ${t.title}`}
                items={[
                  { label: "Play next", icon: ListStart, onSelect: () => music.enqueue([t], true) },
                  { label: "Add to queue", icon: ListEnd, onSelect: () => music.enqueue([t]) },
                  {
                    label: favorite ? "Remove from Favorites" : "Add to Favorites",
                    icon: favorite ? HeartOff : Heart,
                    onSelect: () => void setFavorite([t.id], !favorite),
                  },
                  { label: "Add to playlist", icon: Plus, onSelect: () => setAdding(t) },
                  { label: "Go to album", icon: Disc3, onSelect: () => void navigate(`/music/album/${t.album_id}`) },
                  { label: "Go to artist", icon: User, onSelect: () => void navigate(`/music/artist/${t.artist_id}`) },
                  { label: "Edit details", icon: Pencil, onSelect: () => setEditing(t) },
                ]}
              />
            </div>
          );
        }}
      />
      {editing && <DetailsEditor of={{ what: "file", id: editing.id }} onClose={() => setEditing(null)} />}
      {adding && <AddToPlaylist tracks={[adding]} onClose={() => setAdding(null)} />}
    </>
  );
}
