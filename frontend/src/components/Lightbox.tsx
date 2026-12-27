import { useQuery } from "@tanstack/react-query";
import { ArrowLeft, ChevronLeft, ChevronRight, Download, Heart, Info, MapPin, Pencil, Play, RotateCw, X, ZoomIn, ZoomOut } from "lucide-react";
import { useCallback, useEffect, useRef, useState, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { Link } from "react-router";
import { api, download, fsDownload, thumb } from "../lib/api";
import { bytes, clock, dateTimeLabel } from "../lib/format";
import { DateEditor } from "./DateEditor";
import { DetailsEditor } from "./DetailsEditor";
import { music } from "../lib/music";
import { rotate, setFavorite, type LoadedSource } from "../lib/photos";
import type { Photo } from "../lib/types";
import { VideoClip } from "./VideoClip";
import { toast } from "../lib/ui";
import { Button, cx, IconButton, LiveIcon } from "./ui";

interface Detail {
  id: number;
  /** Written by hand. */
  title?: string | null;
  description?: string | null;
  name: string;
  path: string;
  dir: string;
  size: number;
  duration_ms: number;
  taken_at: string;
  corrected_at: string | null;
  undated: boolean;
  is_video: boolean;
  width: number;
  height: number;
  camera_make: string | null;
  camera_model: string | null;
  lens: string | null;
  iso: number | null;
  aperture: number | null;
  exposure: string | null;
  focal_length: number | null;
  latitude: number | null;
  longitude: number | null;
  /** Clip of a Live Photo. */
  motion?: number | null;
  albums: { id: number; name: string }[];
}

const useDetail = (id: number | undefined, enabled = true) =>
  useQuery({
    queryKey: ["photo", id],
    queryFn: () => api.get<Detail>(`/photos/${id}`),
    enabled: enabled && id !== undefined,
  });

const MAX_ZOOM = 8;
const FIT = { scale: 1, x: 0, y: 0 };

/** Image with wheel, pinch, double-click and drag; swipes change photo when not zoomed. */
function ZoomImage({
  photo,
  view,
  setView,
  onSwipe,
  onClose,
}: {
  photo: Photo;
  view: typeof FIT;
  setView: (v: typeof FIT) => void;
  onSwipe: (d: number) => void;
  onClose: () => void;
}) {
  const box = useRef<HTMLDivElement>(null);
  const [sharp, setSharp] = useState(false);
  const pointers = useRef(new Map<number, { x: number; y: number }>());
  const gesture = useRef({ x: 0, y: 0, view: FIT, distance: 0 });
  const [drag, setDrag] = useState({ x: 0, y: 0 });
  const latest = useRef(view);
  latest.current = view;

  const zoomAt = useCallback(
    (scale: number, cx: number, cy: number, from = latest.current) => {
      const r = box.current?.getBoundingClientRect();
      if (!r) return;
      scale = Math.min(MAX_ZOOM, Math.max(1, scale));
      if (scale === 1) return setView(FIT);
      const px = cx - r.left - r.width / 2;
      const py = cy - r.top - r.height / 2;
      const k = scale / from.scale;
      setView({ scale, x: px - (px - from.x) * k, y: py - (py - from.y) * k });
    },
    [setView],
  );

  useEffect(() => {
    const el = box.current;
    if (!el) return;
    // React registers wheel listeners as passive, which can't prevent page zoom.
    const wheel = (e: WheelEvent) => {
      e.preventDefault();
      zoomAt(latest.current.scale * Math.exp(-e.deltaY * 0.002), e.clientX, e.clientY);
    };
    el.addEventListener("wheel", wheel, { passive: false });
    return () => el.removeEventListener("wheel", wheel);
  }, [zoomAt]);

  const begin = () => {
    const [a, b] = [...pointers.current.values()];
    gesture.current = {
      x: b ? (a.x + b.x) / 2 : a.x,
      y: b ? (a.y + b.y) / 2 : a.y,
      view: latest.current,
      distance: b ? Math.hypot(a.x - b.x, a.y - b.y) : 0,
    };
  };
  const end = (e: React.PointerEvent) => {
    if (!pointers.current.delete(e.pointerId)) return;
    if (pointers.current.size) return begin();
    if (e.type === "pointerup" && latest.current.scale === 1) {
      if (Math.abs(drag.x) > 60 && Math.abs(drag.x) > Math.abs(drag.y)) onSwipe(drag.x < 0 ? 1 : -1);
      else if (drag.y > 110) onClose();
    }
    setDrag({ x: 0, y: 0 });
  };

  const zoomed = view.scale > 1;
  return (
    <div
      ref={box}
      className={cx("absolute inset-0 touch-none overflow-hidden select-none", zoomed && "cursor-grab active:cursor-grabbing")}
      onDoubleClick={(e) => zoomAt(zoomed ? 1 : 2.5, e.clientX, e.clientY)}
      onPointerDown={(e) => {
        if (e.pointerType === "mouse" && e.button !== 0) return;
        e.currentTarget.setPointerCapture(e.pointerId);
        pointers.current.set(e.pointerId, { x: e.clientX, y: e.clientY });
        begin();
      }}
      onPointerMove={(e) => {
        if (!pointers.current.has(e.pointerId)) return;
        pointers.current.set(e.pointerId, { x: e.clientX, y: e.clientY });
        const g = gesture.current;
        const [a, b] = [...pointers.current.values()];
        if (b) {
          zoomAt((g.view.scale * Math.hypot(a.x - b.x, a.y - b.y)) / g.distance, g.x, g.y, g.view);
        } else if (latest.current.scale > 1) {
          setView({ scale: g.view.scale, x: g.view.x + a.x - g.x, y: g.view.y + a.y - g.y });
        } else if (e.pointerType !== "mouse") {
          setDrag({ x: a.x - g.x, y: Math.max(0, a.y - g.y) });
        }
      }}
      onPointerUp={end}
      onPointerCancel={end}
    >
      <div
        className="relative flex size-full items-center justify-center"
        style={{ transform: `translate(${view.x + drag.x}px, ${view.y + drag.y}px) scale(${view.scale})` }}
      >
        {/* The grid thumbnail paints immediately; the large version replaces it when decoded. */}
        <img src={thumb(photo.id, "md", photo.r)} alt="" draggable={false} className="absolute size-full object-contain" />
        <img
          src={thumb(photo.id, "lg", photo.r)}
          alt=""
          draggable={false}
          onLoad={() => setSharp(true)}
          className={cx("absolute size-full object-contain transition-opacity duration-150", sharp ? "opacity-100" : "opacity-0")}
        />
      </div>
    </div>
  );
}

export function Lightbox({
  source,
  index,
  onIndex,
  onClose,
  onPlay,
}: {
  source: LoadedSource;
  index: number;
  onIndex: (i: number) => void;
  onClose: () => void;
  onPlay: (index: number) => void;
}) {
  const photo = source.get(index);
  const [view, setView] = useState(FIT);
  const [info, setInfo] = useState(false);
  const [chrome, setChrome] = useState(true);
  const { load, get, count } = source;
  const root = useRef<HTMLDivElement>(null);

  useEffect(() => {
    void load(index - 3, index + 3).catch(() => undefined);
  }, [load, index]);
  useEffect(() => setView(FIT), [index]);
  // Decode the neighbours ahead of time so that moving is instant.
  useEffect(() => {
    if (!photo) return;
    const t = setTimeout(() => {
      for (const i of [index + 1, index - 1, index + 2]) {
        const p = get(i);
        if (p) new Image().src = thumb(p.id, p.v ? "md" : "lg", p.r);
      }
    }, 60);
    return () => clearTimeout(t);
  }, [photo, get, index]);

  const go = useCallback(
    (d: number) => {
      const next = index + d;
      if (next >= 0 && next < count) onIndex(next);
    },
    [index, count, onIndex],
  );
  const favorite = useCallback(() => {
    if (photo) void setFavorite(source, [photo.id], !photo.f);
  }, [photo, source]);

  const [turning, setTurning] = useState(false);
  const turn = useCallback(async () => {
    if (!photo || turning) return;
    setTurning(true);
    await rotate(source, photo);
    setTurning(false);
  }, [photo, source, turning]);

  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if (e.ctrlKey || e.metaKey || e.altKey || (e.target as HTMLElement).closest("dialog, input, [popover]")) return;
      if (e.key === "ArrowRight") go(1);
      else if (e.key === "ArrowLeft") go(-1);
      else if (e.key === "Escape") onClose();
      else if (e.key === "i") setInfo((v) => !v);
      else if (e.key === "f") favorite();
      else if (e.key === "r") void turn();
      else if (e.key === "+" || e.key === "=") setView((v) => ({ ...v, scale: Math.min(MAX_ZOOM, v.scale * 1.5) }));
      else if (e.key === "-") setView((v) => (v.scale <= 1.5 ? FIT : { ...v, scale: v.scale / 1.5 }));
      else if (e.key === "0") setView(FIT);
      else return;
      e.preventDefault();
    };
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, [go, onClose, favorite, turn]);
  useEffect(() => {
    const before = document.activeElement as HTMLElement | null;
    root.current?.focus();
    return () => before?.focus?.({ preventScroll: true });
  }, []);
  useEffect(() => {
    if (photo?.v) music.pause();
  }, [photo?.id, photo?.v]);

  const [live, setLive] = useState(false);
  useEffect(() => setLive(false), [photo?.id]);
  const { data: detail } = useDetail(photo?.id, info);
  const save = async () => {
    if (!photo) return;
    const d = detail ?? (await api.get<Detail>(`/photos/${photo.id}`));
    download(fsDownload(d.path));
  };

  return createPortal(
    <div ref={root} tabIndex={-1} role="dialog" aria-label="Photo viewer" className="fixed inset-0 z-40 flex bg-black outline-none">
      <div
        className="relative min-w-0 flex-1"
        onClick={(e) => {
          if (!(e.target as HTMLElement).closest("button, video, a")) setChrome((c) => !c);
        }}
      >
        {photo?.v ? (
          <VideoClip key={photo.id} id={photo.id} rotation={photo.r} controls className="absolute inset-0 size-full object-contain" />
        ) : (
          photo && (
            <ZoomImage key={`${photo.id}-${photo.r}`} photo={photo} view={view} setView={setView} onSwipe={go} onClose={onClose} />
          )
        )}
        {photo?.l && live && (
          <VideoClip
            key={photo.l}
            id={photo.l}
            still={photo.id}
            rotation={photo.r}
            className="fade-in absolute inset-0 size-full"
            onEnded={() => setLive(false)}
            onError={() => {
              setLive(false);
              toast("This Live Photo can't be played", true);
            }}
          />
        )}
        <div
          className={cx(
            "absolute inset-x-0 top-0 flex items-center gap-1 bg-linear-to-b from-black/70 to-transparent p-3 transition-opacity",
            !chrome && "pointer-events-none opacity-0",
          )}
        >
          <IconButton icon={ArrowLeft} label="Close" onClick={onClose} />
          <span className="flex-1 truncate pl-1 font-medium">{photo && (photo.t ? dateTimeLabel(photo.t) : "No date")}</span>
          {photo?.l && (
            <button
              type="button"
              aria-pressed={live}
              onClick={() => {
                music.pause();
                setView(FIT);
                setLive(!live);
              }}
              className={cx(
                "mr-1 inline-flex h-8 items-center gap-1.5 rounded-full px-3 text-xs font-semibold tracking-wide transition-colors",
                live ? "bg-accent text-accent-ink" : "bg-white/15 text-white hover:bg-white/25",
              )}
            >
              <LiveIcon size={15} /> LIVE
            </button>
          )}
          {photo && !photo.v && (
            <IconButton
              icon={view.scale > 1 ? ZoomOut : ZoomIn}
              label={view.scale > 1 ? "Fit to screen" : "Zoom in"}
              onClick={() => setView(view.scale > 1 ? FIT : { scale: 2.5, x: 0, y: 0 })}
              className="max-sm:hidden"
            />
          )}
          <IconButton icon={RotateCw} label="Rotate" disabled={!photo || turning} onClick={() => void turn()} />
          <IconButton icon={Play} label="Slideshow from here" onClick={() => onPlay(index)} />
          <IconButton icon={Download} label="Download original" onClick={() => void save()} />
          <button
            type="button"
            aria-label={photo?.f ? "Remove from favorites" : "Add to favorites"}
            aria-pressed={photo?.f}
            onClick={favorite}
            className={cx("inline-flex size-10 items-center justify-center rounded-full press press-icon hover:bg-white/10 active:bg-white/20", photo?.f ? "text-accent" : "text-soft")}
          >
            <Heart size={20} fill={photo?.f ? "currentColor" : "none"} />
          </button>
          <IconButton icon={Info} label="Details" active={info} onClick={() => setInfo(!info)} />
        </div>
        {chrome && index > 0 && (
          <button type="button" aria-label="Previous" onClick={() => go(-1)} className="absolute top-1/2 left-4 hidden -translate-y-1/2 rounded-full bg-black/50 p-3 text-white press press-icon hover:bg-black/75 md:block">
            <ChevronLeft />
          </button>
        )}
        {chrome && index < count - 1 && (
          <button type="button" aria-label="Next" onClick={() => go(1)} className="absolute top-1/2 right-4 hidden -translate-y-1/2 rounded-full bg-black/50 p-3 text-white press press-icon hover:bg-black/75 md:block">
            <ChevronRight />
          </button>
        )}
        {photo?.v && (
          <div className="absolute bottom-20 left-1/2 flex -translate-x-1/2 gap-10 md:hidden">
            <IconButton icon={ChevronLeft} label="Previous" className="bg-black/50" onClick={() => go(-1)} />
            <IconButton icon={ChevronRight} label="Next" className="bg-black/50" onClick={() => go(1)} />
          </div>
        )}
      </div>
      <aside
        aria-label="Details"
        aria-hidden={!info}
        className={cx(
          "absolute inset-x-0 bottom-0 z-10 max-h-[60dvh] overflow-hidden rounded-t-3xl bg-sheet transition-[width,transform] md:static md:max-h-none md:rounded-none",
          info ? "translate-y-0 md:w-88" : "invisible translate-y-full md:w-0 md:translate-y-0",
        )}
      >
        <div className="max-h-[60dvh] overflow-y-auto p-6 md:h-full md:max-h-none md:w-88">
          <div className="mb-4 flex items-center justify-between">
            <h2 className="display text-2xl">Details</h2>
            <IconButton icon={X} label="Close details" onClick={() => setInfo(false)} />
          </div>
          {detail && <Details d={detail} onMoved={onClose} />}
        </div>
      </aside>
    </div>,
    document.body,
  );
}

function Details({ d, onMoved }: { d: Detail; onMoved: () => void }) {
  const [dating, setDating] = useState(false);
  const [editing, setEditing] = useState(false);
  const camera = [d.camera_make && !d.camera_model?.startsWith(d.camera_make) && d.camera_make, d.camera_model]
    .filter(Boolean)
    .join(" ");
  const exposure = [
    d.aperture && `f/${Math.round(d.aperture * 10) / 10}`,
    d.exposure && `${d.exposure} s`,
    d.focal_length && `${Math.round(d.focal_length * 10) / 10} mm`,
    d.iso && `ISO ${d.iso}`,
  ].filter(Boolean);
  const pixels = d.width * d.height;
  const rows: [string, ReactNode][] = [
    ["Title", d.title],
    ["Description", d.description && <span className="break-words whitespace-pre-line">{d.description}</span>],
    [
      "Taken",
      <>
        {d.undated ? "No date" : dateTimeLabel(d.corrected_at ?? d.taken_at)}
        <button type="button" className="ml-3 text-accent hover:underline" onClick={() => setDating(true)}>
          Edit
        </button>
        {(d.undated || (d.corrected_at && d.corrected_at !== d.taken_at)) && (
          <span className="block text-xs text-faint">The file says {dateTimeLabel(d.taken_at)}</span>
        )}
        {dating && (
          <DateEditor
            ids={[d.id]}
            date={d.undated ? null : (d.corrected_at ?? d.taken_at)}
            // The photo now sits elsewhere in the timeline, so its position is no longer valid.
            onClose={(saved) => (saved ? onMoved() : setDating(false))}
          />
        )}
      </>,
    ],
    [
      "File",
      <>
        <span className="break-all">{d.name}</span>
        <br />
        <span className="text-soft">
          {d.width} × {d.height}
          {!d.is_video && pixels > 500_000 && ` · ${(pixels / 1e6).toFixed(1)} MP`} · {bytes(d.size)}
          {d.is_video && ` · ${clock(d.duration_ms / 1000)}`}
        </span>
      </>,
    ],
    [
      "Live Photo",
      d.motion && (
        <a className="text-accent hover:underline" href={`/api/files/${d.motion}/stream`} download={d.name.replace(/\.[^.]+$/, ".mov")}>
          Download its video
        </a>
      ),
    ],
    ["Camera", camera && [camera, d.lens].filter(Boolean).join(" · ")],
    ["Exposure", exposure.length > 0 && exposure.join(" · ")],
    [
      "Folder",
      <Link className="break-all hover:text-accent" to={`/photos/folders?path=${encodeURIComponent(d.dir)}`}>
        {d.dir}
      </Link>,
    ],
    [
      "Albums",
      d.albums.length > 0 &&
        d.albums.map((a) => (
          <Link key={a.id} className="mr-3 hover:text-accent" to={`/photos/albums/${a.id}`}>
            {a.name}
          </Link>
        )),
    ],
    [
      "Location",
      d.latitude !== null && d.longitude !== null && (
        <a
          target="_blank"
          rel="noreferrer"
          className="inline-flex items-center gap-1.5 text-accent hover:underline"
          href={`https://www.openstreetmap.org/?mlat=${d.latitude}&mlon=${d.longitude}#map=15/${d.latitude}/${d.longitude}`}
        >
          <MapPin size={14} />
          {d.latitude.toFixed(5)}, {d.longitude.toFixed(5)}
        </a>
      ),
    ],
  ];
  return (
    <dl className="space-y-4 text-sm">
      <Button icon={Pencil} onClick={() => setEditing(true)}>
        Edit details
      </Button>
      {editing && (
        <DetailsEditor
          of={{ what: "file", id: d.id }}
          // With another date it now sits elsewhere in the timeline.
          onClose={(saved) => (saved ? onMoved() : setEditing(false))}
        />
      )}
      {rows.map(
        ([k, v]) =>
          v && (
            <div key={k}>
              <dt className="mb-1 text-[13px] text-faint">{k}</dt>
              <dd>{v}</dd>
            </div>
          ),
      )}
    </dl>
  );
}
