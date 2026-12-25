import { useQuery } from "@tanstack/react-query";
import { ChevronLeft, ChevronRight, Disc3, ListMusic, Music, Pause, Play, Settings2, X } from "lucide-react";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { api, artwork, thumb } from "../lib/api";
import { currentTrack, music, useMusic } from "../lib/music";
import { changeSettings, stopSlideshow, useSlideshow, type Slide, type SlideshowSettings, type Transition } from "../lib/slideshow";
import type { Album, Page, Playlist, Track } from "../lib/types";
import { attempt } from "../lib/ui";
import { VideoClip } from "./VideoClip";
import { cx, IconButton, Modal, Picture, Select, Spinner, Switch } from "./ui";

function arrange(slides: Slide[], order: SlideshowSettings["order"]): Slide[] {
  if (order === "newest") return slides;
  if (order === "oldest") return slides.toReversed();
  const a = [...slides];
  for (let i = a.length - 1; i > 0; i--) {
    const j = Math.floor(Math.random() * (i + 1));
    [a[i], a[j]] = [a[j], a[i]];
  }
  return a;
}

export function Slideshow() {
  const slides = useSlideshow((s) => s.slides);
  return slides && createPortal(<Player slides={slides} />, document.body);
}

const ANIMATION: Record<Transition, string> = {
  fade: "slide-in-fade 900ms ease both",
  push: "slide-in-push 700ms cubic-bezier(.3,.7,.2,1) both",
  zoom: "slide-in-zoom 900ms ease-out both",
  none: "none",
};

/** Loads and decodes an image so that a transition never starts half painted. */
const ready = async ([id, , rotation]: Slide) => {
  const img = new Image();
  img.src = thumb(id, "lg", rotation);
  await img.decode();
};

function Player({ slides }: { slides: Slide[] }) {
  const settings = useSlideshow((s) => s.settings);
  const list = useMemo(() => arrange(slides, settings.order), [slides, settings.order]);
  const [shown, setShown] = useState({ index: 0, turn: 0, previous: null as Slide | null });
  const [paused, setPaused] = useState(false);
  const [panel, setPanel] = useState(false);
  const [picking, setPicking] = useState(false);
  const [idle, setIdle] = useState(false);
  const root = useRef<HTMLDivElement>(null);
  const track = useMusic(currentTrack);
  const musicPlaying = useMusic((s) => s.playing);
  const index = Math.min(shown.index, list.length - 1);
  const isVideo = list[index][1];
  const target = useRef(0);

  useEffect(() => {
    target.current = 0;
    setShown({ index: 0, turn: 0, previous: null });
  }, [list]);

  const go = useCallback(
    async (step: number, automatic = false) => {
      let next = target.current + step;
      if (next >= list.length || next < 0) {
        if (automatic && !settings.loop) return stopSlideshow();
        next = (next + list.length) % list.length;
      }
      target.current = next;
      if (!list[next][1]) await ready(list[next]).catch(() => undefined);
      // Another change happened while loading.
      if (target.current !== next) return;
      setShown((s) => ({ index: next, turn: s.turn + 1, previous: list[Math.min(s.index, list.length - 1)] }));
    },
    [list, settings.loop],
  );

  const stopped = paused || panel || picking;
  useEffect(() => {
    if (stopped || isVideo) return;
    const t = setTimeout(() => void go(1, true), settings.seconds * 1000);
    return () => clearTimeout(t);
  }, [stopped, isVideo, shown.turn, settings.seconds, go]);
  // Fetch the next one while this one is on screen.
  useEffect(() => {
    const next = list[(index + 1) % list.length];
    if (next && !next[1]) void ready(next).catch(() => undefined);
  }, [index, list]);

  useEffect(() => {
    root.current?.focus();
    const key = (e: KeyboardEvent) => {
      if ((e.target as HTMLElement).closest("dialog, input, [popover]")) return;
      if (e.key === "ArrowRight") void go(1);
      else if (e.key === "ArrowLeft") void go(-1);
      else if (e.key === " " && !(e.target as HTMLElement).closest("[aria-haspopup]")) setPaused((p) => !p);
      else if (e.key === "Escape") stopSlideshow();
      else return;
      e.preventDefault();
      e.stopPropagation();
    };
    window.addEventListener("keydown", key, true);
    return () => window.removeEventListener("keydown", key, true);
  }, [go]);
  // Leaving fullscreen with Escape ends the slideshow.
  useEffect(() => {
    const change = () => !document.fullscreenElement && stopSlideshow();
    document.addEventListener("fullscreenchange", change);
    return () => document.removeEventListener("fullscreenchange", change);
  }, []);
  // Keep the screen on.
  useEffect(() => {
    let lock: WakeLockSentinel | undefined;
    let ended = false;
    void navigator.wakeLock
      ?.request("screen")
      .then((l) => (ended ? void l.release() : (lock = l)))
      .catch(() => undefined);
    return () => {
      ended = true;
      void lock?.release();
    };
  }, []);

  const timer = useRef<ReturnType<typeof setTimeout>>(undefined);
  const wake = useCallback(() => {
    setIdle(false);
    clearTimeout(timer.current);
    timer.current = setTimeout(() => setIdle(true), 2500);
  }, []);
  useEffect(() => {
    wake();
    return () => clearTimeout(timer.current);
  }, [wake]);
  const hidden = idle && !stopped;

  const layer = (s: Slide, entering: boolean) => {
    const [sid, video, rotation] = s;
    return (
      <div className="absolute inset-0 bg-black" style={{ animation: entering && shown.turn > 0 ? ANIMATION[settings.transition] : undefined }}>
        {video && entering ? (
          <VideoClip
            id={sid}
            rotation={rotation}
            className="size-full object-contain"
            muted={musicPlaying}
            onEnded={() => void go(1, true)}
            onError={() => void go(1, true)}
          />
        ) : (
          <img
            src={thumb(sid, "lg", rotation)}
            alt=""
            className="size-full object-contain"
            style={
              settings.motion
                ? {
                    animation: `${sid % 2 ? "pan-a" : "pan-b"} ${settings.seconds + 1.5}s linear both`,
                    animationPlayState: stopped ? "paused" : "running",
                  }
                : undefined
            }
          />
        )}
      </div>
    );
  };

  return (
    <div
      ref={root}
      tabIndex={-1}
      role="dialog"
      aria-label="Slideshow"
      onPointerMove={wake}
      onPointerDown={wake}
      className={cx("fixed inset-0 z-45 overflow-hidden bg-black outline-none", hidden && "cursor-none")}
    >
      {shown.previous && <div key={`p${shown.turn - 1}`}>{layer(shown.previous, false)}</div>}
      <div key={`s${shown.turn}`}>{layer(list[index], true)}</div>

      <div
        className={cx(
          "absolute inset-x-0 bottom-0 bg-linear-to-t from-black/85 to-transparent px-4 pt-16 pb-4 transition-opacity",
          hidden && "pointer-events-none opacity-0",
        )}
      >
        {panel && (
          <div className="mb-4 flex flex-wrap items-center gap-x-6 gap-y-3 rounded-2xl bg-panel/95 px-6 py-5 text-sm">
            <label className="flex items-center gap-3">
              <span className="w-24 text-soft">{settings.seconds} s per photo</span>
              <input
                type="range"
                min={1}
                max={30}
                value={settings.seconds}
                onChange={(e) => changeSettings({ seconds: Number(e.target.value) })}
              />
            </label>
            <Select<Transition>
              label="Transition"
              value={settings.transition}
              onChange={(transition) => changeSettings({ transition })}
              options={[
                ["fade", "Fade"],
                ["push", "Slide"],
                ["zoom", "Zoom"],
                ["none", "No transition"],
              ]}
            />
            <Select<SlideshowSettings["order"]>
              label="Order"
              value={settings.order}
              onChange={(order) => changeSettings({ order })}
              options={[
                ["oldest", "Oldest first"],
                ["newest", "Newest first"],
                ["shuffle", "Shuffle"],
              ]}
            />
            <Switch label="Pan and zoom" checked={settings.motion} onChange={(motion) => changeSettings({ motion })} />
            <Switch label="Loop" checked={settings.loop} onChange={(loop) => changeSettings({ loop })} />
          </div>
        )}
        <div className="flex items-center gap-1">
          <IconButton icon={ChevronLeft} label="Previous" onClick={() => void go(-1)} />
          <IconButton icon={paused ? Play : Pause} label={paused ? "Play" : "Pause"} onClick={() => setPaused(!paused)} />
          <IconButton icon={ChevronRight} label="Next" onClick={() => void go(1)} />
          <span className="ml-2 flex-1 text-sm text-soft tabular-nums">
            {index + 1} / {list.length}
          </span>
          {track && (
            <button type="button" onClick={music.toggle} className="mr-1 hidden max-w-56 items-center gap-2 truncate text-xs text-soft hover:text-ink sm:flex">
              {musicPlaying ? <Pause size={14} /> : <Play size={14} />}
              <span className="truncate">{track.title}</span>
            </button>
          )}
          <IconButton icon={Music} label="Background music" active={musicPlaying} onClick={() => setPicking(true)} />
          <IconButton icon={Settings2} label="Slideshow settings" active={panel} onClick={() => setPanel(!panel)} />
          <IconButton icon={X} label="End slideshow" onClick={stopSlideshow} />
        </div>
      </div>
      {picking && <MusicPicker onClose={() => setPicking(false)} />}
    </div>
  );
}

function MusicPicker({ onClose }: { onClose: () => void }) {
  const playlists = useQuery({ queryKey: ["playlists"], queryFn: () => api.get<Playlist[]>("/music/playlists") });
  const [q, setQ] = useState("");
  const albums = useQuery({
    queryKey: ["albums", "picker", q],
    queryFn: async () =>
      q.trim()
        ? (await api.get<{ albums: Album[] }>("/search", { q })).albums
        : (await api.get<Page<Album>>("/music/albums", { sort: "added", limit: 100 })).items,
    placeholderData: (d) => d,
  });
  const playing = useMusic((s) => s.playing);
  const start = async (path: string) => {
    onClose();
    await attempt(async () => {
      const { tracks } = await api.get<{ tracks: Track[] }>(path);
      music.play(tracks);
      useMusic.setState({ repeat: "all" });
    });
  };
  const row = "flex w-full items-center gap-3 rounded-xl p-2 text-left text-sm hover:bg-raised";
  return (
    <Modal title="Background music" onClose={onClose}>
      <input
        type="search"
        aria-label="Search albums"
        placeholder="Search albums"
        value={q}
        onChange={(e) => setQ(e.target.value)}
        className="mb-3 w-full rounded-full bg-bg px-4 py-2.5 text-sm outline-none focus:ring-2 focus:ring-accent"
      />
      <div className="h-80 overflow-y-auto">
        {playing && (
          <button type="button" className={row} onClick={() => (music.pause(), onClose())}>
            <span className="flex size-10 items-center justify-center rounded-md bg-raised">
              <Pause size={16} />
            </span>
            Stop the music
          </button>
        )}
        {!q &&
          playlists.data
            ?.filter((p) => p.tracks > 0)
            .map((p) => (
              <button key={`p${p.id}`} type="button" className={row} onClick={() => void start(`/music/playlists/${p.id}`)}>
                <Picture src={p.cover && artwork(p.cover)} icon={ListMusic} className="size-10 rounded-md" />
                <span className="truncate">{p.name}</span>
              </button>
            ))}
        {albums.isPending && <Spinner />}
        {albums.data?.map((a) => (
          <button key={a.id} type="button" className={row} onClick={() => void start(`/music/albums/${a.id}`)}>
            <Picture src={a.cover && artwork(a.cover)} icon={Disc3} className="size-10 rounded-md" />
            <span className="min-w-0">
              <span className="block truncate">{a.title}</span>
              <span className="block truncate text-xs text-faint">{a.artist}</span>
            </span>
          </button>
        ))}
        {albums.data?.length === 0 && <p className="py-10 text-center text-sm text-faint">No albums found</p>}
      </div>
    </Modal>
  );
}
