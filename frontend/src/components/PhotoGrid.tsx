import { useQuery } from "@tanstack/react-query";
import { useVirtualizer } from "@tanstack/react-virtual";
import { CalendarClock, Check, CircleCheck, Download, FolderPlus, Heart, Image as ImageIcon, ImageMinus, Play, Plus, X } from "lucide-react";
import { createPortal } from "react-dom";
import { memo, useCallback, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { useNavigate, useSearchParams } from "react-router";
import { api, downloadZip, queryClient, thumb } from "../lib/api";
import { clock, count, dayLabel, isUndated, localDate, monthLabel, yearLabel } from "../lib/format";
import { currentTrack, useMusic } from "../lib/music";
import { allIds, setFavorite, usePhotoSource } from "../lib/photos";
import { startSlideshow, useSlideshow, type Slide } from "../lib/slideshow";
import { buildRows, groupBuckets, rowAt, type Grouping, type Row } from "../lib/timeline";
import type { Photo, PhotoAlbum, PhotoFilter } from "../lib/types";
import { attempt, prompt } from "../lib/ui";
import { DateEditor } from "./DateEditor";
import { Lightbox } from "./Lightbox";
import { ScrollContext, useBox } from "./scroll";
import { Button, cx, Failure, IconButton, LiveIcon, Modal, Picture, Spinner, tab, tabsClass } from "./ui";

const GAP = 4;
const HEADER = 48;
/** Smallest cell and columns on phones for each zoom level. */
const CELL: Record<Grouping, [number, number]> = { day: [150, 3], month: [118, 4], year: [74, 6] };

const label = (day: string, grouping: Grouping) =>
  grouping === "day" ? dayLabel(day) : grouping === "month" ? monthLabel(day) : yearLabel(day);

const Cell = memo(function Cell({
  photo,
  index,
  size,
  selected,
  selecting,
  onOpen,
  onSelect,
}: {
  photo: Photo | undefined;
  index: number;
  size: number;
  selected: boolean;
  selecting: boolean;
  onOpen: (index: number) => void;
  onSelect: (index: number, range: boolean) => void;
}) {
  const press = useRef<ReturnType<typeof setTimeout>>(undefined);
  const long = useRef(false);
  if (!photo) return <div className="bg-raised/60" />;
  const placeholder = photo.p ? `url(data:image/webp;base64,${photo.p})` : undefined;
  return (
    <div
      className="group relative overflow-hidden rounded-md bg-raised bg-cover bg-center select-none"
      style={{ backgroundImage: placeholder }}
      onContextMenu={(e) => long.current && e.preventDefault()}
      onTouchStart={() => {
        long.current = false;
        // Long press starts selecting on touch screens.
        press.current = setTimeout(() => {
          long.current = true;
          onSelect(index, false);
        }, 450);
      }}
      onTouchMove={() => clearTimeout(press.current)}
      onTouchEnd={() => clearTimeout(press.current)}
    >
      <button
        type="button"
        aria-label={`${photo.v ? "Video" : "Photo"}, ${photo.t ? localDate(photo.t).toLocaleDateString() : "no date"}`}
        className="block size-full outline-offset-[-3px]"
        onClick={(e) => {
          if (long.current) {
            long.current = false;
            return;
          }
          if (selecting || e.shiftKey || e.ctrlKey || e.metaKey) onSelect(index, e.shiftKey);
          else onOpen(index);
        }}
      >
        <img
          src={thumb(photo.id, size * window.devicePixelRatio > 340 ? "md" : "sm", photo.r)}
          alt=""
          loading="lazy"
          decoding="async"
          draggable={false}
          onError={(e) => (e.currentTarget.style.visibility = "hidden")}
          className={cx("size-full object-cover transition-transform duration-100", selected && "scale-[0.86] rounded-lg")}
        />
      </button>
      <button
        type="button"
        aria-label={selected ? "Deselect" : "Select"}
        aria-pressed={selected}
        onClick={(e) => onSelect(index, e.shiftKey)}
        className={cx(
          "absolute top-1.5 left-1.5 rounded-full p-0.5",
          selected
            ? "bg-accent text-accent-ink"
            : cx("bg-black/40 text-white/85 hover:bg-black/70", !selecting && "opacity-0 group-hover:opacity-100 focus-visible:opacity-100"),
        )}
      >
        <Check size={size < 100 ? 12 : 16} strokeWidth={3} />
      </button>
      {photo.v && (
        <span className="pointer-events-none absolute top-1.5 right-1.5 flex items-center gap-1 rounded bg-black/55 px-1.5 py-0.5 text-[11px] text-white">
          <Play size={9} fill="currentColor" />
          {size >= 100 && clock(photo.d / 1000)}
        </span>
      )}
      {photo.l && size >= 100 && <LiveIcon size={16} className="pointer-events-none absolute top-2 right-2 text-white drop-shadow" />}
      {photo.f && size >= 100 && (
        <Heart size={15} fill="currentColor" className="pointer-events-none absolute right-2 bottom-2 text-white drop-shadow" />
      )}
    </div>
  );
});

interface Props {
  filter: PhotoFilter;
  title: ReactNode;
  /** Extra buttons in the header. */
  actions?: ReactNode;
  above?: ReactNode;
  empty: ReactNode;
  album?: { id: number; name: string };
}

export function PhotoGrid({ filter, title, actions, above, empty, album }: Props) {
  const { source, query } = usePhotoSource(filter);
  const [grouping, setGrouping] = useState<Grouping>(() => (localStorage.getItem("grouping") as Grouping) || "day");
  const scroll = useContext(ScrollContext);
  const { ref, width, top } = useBox<HTMLDivElement>();
  const [min, mobile] = CELL[grouping];
  const columns = width < 640 ? mobile : Math.max(mobile, Math.floor((width + GAP) / (min + GAP)));
  const cell = width ? (width - GAP * (columns - 1)) / columns : 0;
  const rows = useMemo(
    () => (cell ? buildRows(groupBuckets(source.buckets, grouping), columns, cell, GAP, HEADER) : []),
    [source.buckets, grouping, columns, cell],
  );
  const v = useVirtualizer({
    count: rows.length,
    getScrollElement: () => scroll.current,
    estimateSize: (i) => rows[i].height,
    overscan: 4,
    scrollMargin: top,
  });
  useEffect(() => v.measure(), [v, rows]);
  const visible = v.getVirtualItems();

  // Loads what's on screen. The short delay skips everything passed while scrubbing.
  const first = visible[0] && rows[visible[0].index];
  const last = visible.at(-1) && rows[visible.at(-1)!.index];
  const from = first?.start ?? 0;
  const to = last ? last.start + last.count - 1 : -1;
  const { load } = source;
  const [scrubbing, setScrubbing] = useState(false);
  useEffect(() => {
    if (to < from) return;
    const t = setTimeout(() => void load(from, to).catch(() => undefined), scrubbing ? 150 : 40);
    return () => clearTimeout(t);
  }, [from, to, load, scrubbing]);

  // Selection -----------------------------------------------------------------
  const [selection, setSelection] = useState<Map<number, Photo>>(new Map());
  const anchor = useRef<number | null>(null);
  const filterKey = JSON.stringify(filter);
  useEffect(() => {
    setSelection(new Map());
    anchor.current = null;
  }, [filterKey]);
  const live = useRef(source);
  live.current = source;
  const select = useCallback(async (index: number, range: boolean) => {
    const s = live.current;
    if (range && anchor.current !== null) {
      const [a, b] = [Math.min(anchor.current, index), Math.max(anchor.current, index)];
      await attempt(async () => {
        const photos = await s.range(a, b);
        setSelection((m) => new Map([...m, ...photos.map((p) => [p.id, p] as const)]));
      });
    } else {
      const p = s.get(index);
      if (!p) return;
      setSelection((m) => {
        const next = new Map(m);
        if (!next.delete(p.id)) next.set(p.id, p);
        return next;
      });
    }
    anchor.current = index;
  }, []);
  const selectGroup = async (r: Row) => {
    await attempt(async () => {
      const photos = await source.range(r.start, r.start + r.count - 1);
      setSelection((m) => {
        const next = new Map(m);
        const all = photos.every((p) => next.has(p.id));
        photos.forEach((p) => (all ? next.delete(p.id) : next.set(p.id, p)));
        return next;
      });
    });
  };
  const clear = () => setSelection(new Map());
  useEffect(() => {
    if (!selection.size) return;
    const key = (e: KeyboardEvent) => e.key === "Escape" && !document.querySelector("dialog[open], [role=dialog]") && clear();
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, [selection.size]);

  // Viewer --------------------------------------------------------------------
  // In the URL, so that the back button closes it.
  const [params, setParams] = useSearchParams();
  const navigate = useNavigate();
  const opened = params.get("photo");
  const openedHere = useRef(false);
  const open = useCallback(
    (i: number) => {
      openedHere.current = true;
      setParams((p) => (p.set("photo", String(i)), p));
    },
    [setParams],
  );
  const show = useCallback((i: number) => setParams((p) => (p.set("photo", String(i)), p), { replace: true }), [setParams]);
  const close = useCallback(() => {
    if (openedHere.current) void navigate(-1);
    else setParams((p) => (p.delete("photo"), p), { replace: true });
    openedHere.current = false;
  }, [navigate, setParams]);

  const playAll = () => attempt(async () => startSlideshow(await allIds({ ...filter, recursive: filter.dir ? true : undefined })));
  const playFrom = (index: number) =>
    attempt(async () => {
      const ids = await allIds(filter);
      // Rotated so that the photo on screen comes first in the slideshow's own direction.
      const cut = useSlideshow.getState().settings.order === "newest" ? index : index + 1;
      startSlideshow([...ids.slice(cut), ...ids.slice(0, cut)]);
    });

  const total = source.count;
  return (
    <div className="pr-3 md:pr-8">
      <header className="mb-5 flex flex-wrap items-center justify-between gap-x-6 gap-y-4">
        <div className="min-w-0">
          <h1 className="display truncate pb-0.5 text-2xl md:text-[28px]">
            {title}
            {total > 0 && <span className="ml-2.5 text-base font-normal text-faint">{total.toLocaleString()}</span>}
          </h1>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          {total > 0 && (
            <>
              <div role="group" aria-label="Group by" className={tabsClass}>
                {(["day", "month", "year"] as const).map((g) => (
                  <button
                    key={g}
                    type="button"
                    aria-pressed={g === grouping}
                    onClick={() => {
                      localStorage.setItem("grouping", g);
                      setGrouping(g);
                    }}
                    className={cx(tab(g === grouping), "capitalize")}
                  >
                    {g}
                  </button>
                ))}
              </div>
              <Button compact icon={Play} onClick={() => void playAll()}>
                Slideshow
              </Button>
            </>
          )}
          {actions}
        </div>
      </header>
      {above}
      {query.isPending ? <Spinner /> : query.error ? <Failure error={query.error} retry={() => void query.refetch()} /> : total === 0 && empty}
      <div ref={ref} className="relative" style={{ height: v.getTotalSize() }}>
        {visible.map((item) => {
          const r = rows[item.index];
          if (!r) return null;
          const style = { height: r.height, transform: `translateY(${item.start - top}px)` };
          if (r.kind === "header") {
            return (
              <div key={item.key} className="group absolute inset-x-0 flex items-center gap-2 pt-3" style={style}>
                <h2 className="text-[15px] font-semibold tracking-tight first-letter:uppercase">{label(r.day, grouping)}</h2>
                <button
                  type="button"
                  aria-label={`Select ${label(r.day, grouping)}`}
                  onClick={() => void selectGroup(r)}
                  className={cx("text-faint hover:text-accent focus-visible:opacity-100", !selection.size && "opacity-0 group-hover:opacity-100")}
                >
                  <CircleCheck size={18} />
                </button>
              </div>
            );
          }
          return (
            <div
              key={item.key}
              className="absolute inset-x-0 grid"
              style={{ ...style, paddingBottom: GAP, columnGap: GAP, gridTemplateColumns: `repeat(${columns}, minmax(0, 1fr))` }}
            >
              {Array.from({ length: r.count }, (_, i) => {
                const photo = source.get(r.start + i);
                return (
                  <Cell
                    key={r.start + i}
                    photo={photo}
                    index={r.start + i}
                    size={cell}
                    selected={!!photo && selection.has(photo.id)}
                    selecting={selection.size > 0}
                    onOpen={open}
                    onSelect={select}
                  />
                );
              })}
            </div>
          );
        })}
      </div>
      {rows.length > 0 && <Scrubber rows={rows} top={top} onDrag={setScrubbing} />}
      {selection.size > 0 && (
        <SelectionBar
          photos={selection}
          album={album}
          onClear={clear}
          onFavorite={(value) => {
            void setFavorite(source, [...selection.keys()], value);
            clear();
          }}
        />
      )}
      {opened !== null && total > 0 && (
        <Lightbox
          source={source}
          index={Math.min(Math.max(Number(opened) || 0, 0), total - 1)}
          onIndex={show}
          onClose={close}
          onPlay={(i) => void playFrom(i)}
        />
      )}
    </div>
  );
}

/** Date rail on the right edge: click or drag to reach any month. */
function Scrubber({ rows, top, onDrag }: { rows: Row[]; top: number; onDrag: (active: boolean) => void }) {
  const scroll = useContext(ScrollContext);
  const rail = useRef<HTMLDivElement>(null);
  const [pos, setPos] = useState(0);
  const [hover, setHover] = useState<number | null>(null);
  const [frame, setFrame] = useState({ top: 0, height: 0 });
  const playing = useMusic((s) => !!currentTrack(s));
  const [active, setActive] = useState(false);
  const lastRow = rows[rows.length - 1];
  const height = lastRow.top + lastRow.height;

  useEffect(() => {
    const el = scroll.current;
    if (!el) return;
    const update = () => {
      setPos(Math.min(1, Math.max(0, (el.scrollTop - top) / height)));
    };
    const place = () => {
      const r = el.getBoundingClientRect();
      // The page header covers the first part.
      const covered = parseFloat(getComputedStyle(el).getPropertyValue("--header")) * 16 || 0;
      // The page ends with as much room as the bars floating over it need.
      const page = el.querySelector("main");
      const below = page ? parseFloat(getComputedStyle(page).paddingBottom) - 24 : 0;
      setFrame({ top: r.top + covered, height: r.height - covered - below });
      update();
    };
    place();
    const observer = new ResizeObserver(place);
    observer.observe(el);
    el.addEventListener("scroll", update, { passive: true });
    return () => {
      observer.disconnect();
      el.removeEventListener("scroll", update);
    };
  }, [scroll, height, top, playing]);

  const usable = Math.max(frame.height - 32, 1);
  const marks = useMemo(() => {
    const out: { year: string; at: number }[] = [];
    const months: number[] = [];
    let year = "";
    let month = "";
    for (const r of rows) {
      if (r.kind !== "header") continue;
      const at = r.top / height;
      if (r.day.slice(0, 7) !== month) {
        month = r.day.slice(0, 7);
        if ((at - (months.at(-1) ?? -1)) * usable > 5) months.push(at);
      }
      if (r.day.slice(0, 4) !== year) {
        year = r.day.slice(0, 4);
        // Skips labels that would overlap.
        if (!out.length || (at - out[out.length - 1].at) * usable > 18) out.push({ year, at });
      }
    }
    return { years: out, months };
  }, [rows, height, usable]);

  if (height < frame.height * 1.5) return null;
  const fraction = (y: number) => Math.min(1, Math.max(0, (y - frame.top - 16) / usable));
  const jump = (f: number) => {
    const el = scroll.current;
    if (el) el.scrollTop = f <= 0 ? 0 : top + f * height;
  };
  const shown = active || hover !== null;
  const at = active ? pos : (hover ?? pos);
  return (
    <div
      ref={rail}
      role="slider"
      tabIndex={0}
      aria-label="Date"
      aria-orientation="vertical"
      aria-valuemin={0}
      aria-valuemax={100}
      aria-valuenow={Math.round(pos * 100)}
      aria-valuetext={monthLabel(rows[rowAt(rows, pos * height)].day)}
      onKeyDown={(e) => {
        const step = { ArrowDown: 0.01, ArrowUp: -0.01, PageDown: 0.1, PageUp: -0.1 }[e.key];
        if (step === undefined) return;
        e.preventDefault();
        jump(Math.min(1, Math.max(0, pos + step)));
      }}
      onPointerDown={(e) => {
        e.currentTarget.setPointerCapture(e.pointerId);
        setActive(true);
        onDrag(true);
        jump(fraction(e.clientY));
      }}
      onPointerMove={(e) => {
        const f = fraction(e.clientY);
        if (active) jump(f);
        else if (e.pointerType === "mouse") setHover(f);
      }}
      onPointerUp={() => {
        setActive(false);
        onDrag(false);
      }}
      onPointerCancel={() => {
        setActive(false);
        onDrag(false);
      }}
      onPointerLeave={() => setHover(null)}
      className="group fixed right-0 z-10 w-7 cursor-ns-resize touch-none select-none md:right-2.5 md:w-11"
      style={{ top: frame.top, height: frame.height }}
    >
      <div className="absolute inset-x-0 top-4 bottom-4">
        <div className="hidden md:block">
          {marks.months.map((m) => (
            <span key={m} className="absolute right-2 size-0.5 rounded-full bg-faint/60" style={{ top: `${m * 100}%` }} />
          ))}
          {marks.years.map((y) => (
            <span
              key={y.year}
              className="absolute right-1 -translate-y-1/2 rounded bg-bg px-1 text-[11px] text-soft tabular-nums"
              style={{ top: `${y.at * 100}%` }}
            >
              {isUndated(y.year) ? "–" : y.year}
            </span>
          ))}
        </div>
        <span
          className={cx(
            "absolute right-0 rounded-full bg-accent transition-[width,height]",
            "h-9 w-1.5 -translate-y-1/2 md:h-0.5 md:w-full",
            active && "w-2.5 md:w-full",
          )}
          style={{ top: `${pos * 100}%` }}
        />
        {shown && (
          <span
            className="pointer-events-none absolute right-full mr-2 -translate-y-1/2 rounded-full bg-raised px-4 py-2 text-sm whitespace-nowrap shadow-lg first-letter:uppercase"
            style={{ top: `${at * 100}%` }}
          >
            {monthLabel(rows[rowAt(rows, at * height)].day)}
          </span>
        )}
      </div>
    </div>
  );
}

function SelectionBar({
  photos,
  album,
  onClear,
  onFavorite,
}: {
  photos: Map<number, Photo>;
  album?: { id: number; name: string };
  onClear: () => void;
  onFavorite: (value: boolean) => void;
}) {
  const [adding, setAdding] = useState(false);
  const [dating, setDating] = useState(false);
  const ids = [...photos.keys()];
  const allFavorite = [...photos.values()].every((p) => p.f);
  const play = () => {
    const slides = [...photos.values()].sort((a, b) => (b.t ?? "").localeCompare(a.t ?? "") || b.id - a.id).map((p): Slide => [p.id, p.v, p.r]);
    startSlideshow(slides);
  };
  const remove = async () => {
    if (!album) return;
    const ok = await attempt(() => api.delete(`/photos/albums/${album.id}/items`, { ids }), `Removed from ${album.name}`);
    if (ok) {
      onClear();
      void queryClient.invalidateQueries({ queryKey: ["photos"] });
      void queryClient.invalidateQueries({ queryKey: ["photo-albums"] });
    }
  };
  return createPortal(
    <div className="fixed right-0 left-(--side) top-[calc(var(--header)+0.5rem)] z-35 mx-auto flex w-max max-w-[calc(100vw-1rem)] items-center gap-0.5 glass rounded-full px-2 py-1.5 max-sm:flex-wrap max-sm:justify-center max-sm:rounded-2xl">
      <IconButton icon={X} label="Clear selection" onClick={onClear} />
      <span className="px-1.5 text-sm whitespace-nowrap tabular-nums">{ids.length.toLocaleString()} selected</span>
      <IconButton icon={Play} label="Play slideshow" onClick={play} />
      <IconButton icon={Plus} label="Add to album" onClick={() => setAdding(true)} />
      <IconButton
        icon={Heart}
        label={allFavorite ? "Remove from favorites" : "Add to favorites"}
        active={allFavorite}
        onClick={() => onFavorite(!allFavorite)}
      />
      <IconButton icon={CalendarClock} label="Edit date" onClick={() => setDating(true)} />
      <IconButton icon={Download} label="Download" onClick={() => void attempt(() => downloadZip({ ids }))} />
      {album && <IconButton icon={ImageMinus} label="Remove from album" onClick={() => void remove()} />}
      {dating && (
        <DateEditor
          ids={ids}
          date={ids.length === 1 ? photos.get(ids[0])?.t : null}
          onClose={(saved) => {
            setDating(false);
            if (saved) onClear();
          }}
        />
      )}
      {adding && (
        <AlbumPicker
          ids={ids}
          onClose={(done) => {
            setAdding(false);
            if (done) onClear();
          }}
        />
      )}
    </div>,
    document.body,
  );
}

export const usePhotoAlbums = () =>
  useQuery({ queryKey: ["photo-albums"], queryFn: () => api.get<PhotoAlbum[]>("/photos/albums") });

export async function createAlbum(ids: number[] = []): Promise<number | null> {
  const name = await prompt({ title: "New album", label: "Name", action: "Create" });
  if (!name) return null;
  let id: number | null = null;
  await attempt(async () => {
    id = (await api.post<{ id: number }>("/photos/albums", { name, ids })).id;
  }, `Created ${name}`);
  void queryClient.invalidateQueries({ queryKey: ["photo-albums"] });
  return id;
}

function AlbumPicker({ ids, onClose }: { ids: number[]; onClose: (done: boolean) => void }) {
  const { data } = usePhotoAlbums();
  const row = "flex w-full items-center gap-3 rounded-xl p-2 text-left text-sm hover:bg-raised";
  const add = async (a: PhotoAlbum) => {
    const ok = await attempt(() => api.post(`/photos/albums/${a.id}/items`, { ids }), `Added to ${a.name}`);
    void queryClient.invalidateQueries({ queryKey: ["photo-albums"] });
    void queryClient.invalidateQueries({ queryKey: ["photos"] });
    if (ok) onClose(true);
  };
  return (
    <Modal title={`Add ${count(ids.length, "item")} to an album`} onClose={() => onClose(false)}>
      <button type="button" className={row} onClick={async () => (await createAlbum(ids)) !== null && onClose(true)}>
        <span className="flex size-11 items-center justify-center rounded-md bg-raised text-accent">
          <FolderPlus size={18} />
        </span>
        New album
      </button>
      {data?.map((a) => (
        <button key={a.id} type="button" className={row} onClick={() => void add(a)}>
          <Picture src={a.cover ? thumb(a.cover, "sm") : null} icon={ImageIcon} className="size-11 rounded-md" />
          <span className="min-w-0 flex-1 truncate">{a.name}</span>
          <span className="text-faint">{a.count}</span>
        </button>
      ))}
    </Modal>
  );
}

