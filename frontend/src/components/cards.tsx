import { Check, ChevronLeft, ChevronRight, Clapperboard, Disc3, Play, Star, User } from "lucide-react";
import { useEffect, useRef, useState, type ReactNode } from "react";
import { Link } from "react-router";
import { artwork, thumb } from "../lib/api";
import { count, episodeCode } from "../lib/format";
import type { Album, Artist, Card, Playable } from "../lib/types";
import { IconButton, Picture } from "./ui";

export const POSTER_HEIGHT = (w: number) => w * 1.5 + 48;
export const COVER_HEIGHT = (w: number) => w + 48;

function Caption({ title, detail }: { title: string; detail?: ReactNode }) {
  return (
    <div className="h-12 pt-2.5 text-[13px] leading-[18px]">
      <div className="truncate font-medium" title={title}>
        {title}
      </div>
      <div className="truncate text-xs leading-[18px] text-faint">{detail}</div>
    </div>
  );
}

export function PosterCard({ item }: { item: Card }) {
  const left = item.total - item.watched;
  return (
    <Link to={`/title/${item.id}`} className="group block">
      <div className="frame">
        {item.poster ? (
          <Picture src={artwork(item.poster)} icon={Clapperboard} className="aspect-2/3" />
        ) : (
          // Without a poster, a frame of the video and the title make one.
          <div className="flex aspect-2/3 flex-col bg-panel">
            <Picture src={item.thumb_file ? thumb(item.thumb_file, "md") : null} icon={Clapperboard} className="aspect-4/3 w-full shrink-0" />
            <span className="display line-clamp-4 px-3 pt-3 text-sm leading-snug! text-soft break-words">{item.title}</span>
          </div>
        )}
        {item.rating > 0 && (
          <span className="absolute inset-x-0 bottom-0 flex items-center gap-1 bg-linear-to-t from-black/85 to-transparent px-3 pt-10 pb-2.5 text-sm font-medium opacity-0 transition-opacity group-hover:opacity-100">
            <Star size={13} fill="currentColor" className="text-white" />
            {item.rating.toFixed(1)}
          </span>
        )}
        {left === 0 ? (
          <span className="absolute top-1.5 right-1.5 rounded-full bg-black/65 p-1 text-accent" title="Watched">
            <Check size={13} strokeWidth={3.5} />
          </span>
        ) : (
          item.kind === "show" && (
            <span className="absolute top-1.5 right-1.5 rounded-full bg-black/65 px-2 py-0.5 text-[11px] font-semibold" title="Unwatched episodes">
              {left}
            </span>
          )
        )}
      </div>
      <Caption
        title={item.title}
        detail={[item.year || null, item.kind === "show" && count(item.total, "episode")].filter(Boolean).join(" · ")}
      />
    </Link>
  );
}

export function ProgressCard({ item }: { item: Playable }) {
  const image = item.still ?? item.backdrop;
  const detail =
    item.number !== null && item.season !== null
      ? `${episodeCode(item.season, item.number)}${item.episode ? ` · ${item.episode}` : ""}`
      : item.position_ms > 0
        ? `${Math.max(1, Math.round((item.duration_ms - item.position_ms) / 60_000))} min left`
        : "";
  return (
    <Link to={`/watch/${item.file_id}`} className="group block">
      <div className="frame">
        <Picture src={image ? artwork(image) : thumb(item.file_id, "md")} icon={Clapperboard} className="aspect-video" />
        <div className="absolute inset-0 flex items-center justify-center bg-black/30 opacity-0 transition-opacity group-hover:opacity-100">
          <span className="glass flat flex size-13 items-center justify-center rounded-full">
            <Play className="ml-0.5 size-6 fill-white text-white" />
          </span>
        </div>
        {item.position_ms > 0 && item.duration_ms > 0 && (
          <div className="absolute inset-x-3 bottom-3 h-1 overflow-hidden rounded-full bg-black/45">
            <div className="h-full rounded-full bg-white" style={{ width: `${(item.position_ms / item.duration_ms) * 100}%` }} />
          </div>
        )}
      </div>
      <Caption title={item.title} detail={detail} />
    </Link>
  );
}

export function AlbumCard({ item, showYear }: { item: Album; showYear?: boolean }) {
  return (
    <Link to={`/music/album/${item.id}`} className="group block">
      <div className="frame">
        <Picture src={item.cover && artwork(item.cover)} icon={Disc3} className="aspect-square" />
      </div>
      <Caption title={item.title} detail={showYear ? item.year || item.artist : item.artist} />
    </Link>
  );
}

export function ArtistCard({ item }: { item: Artist }) {
  const image = item.image ?? item.cover;
  return (
    <Link to={`/music/artist/${item.id}`} className="group block text-center">
      <div className="frame rounded-full">
        <Picture src={image && artwork(image)} icon={User} className="aspect-square" />
      </div>
      <Caption title={item.name} detail={count(item.albums, "album")} />
    </Link>
  );
}

export function SectionTitle({ title, to, children }: { title: string; to?: string; children?: ReactNode }) {
  return (
    <div className="mb-3 flex min-h-9 items-center justify-between gap-4">
      <h2 className="display text-xl">
        {to ? (
          <Link to={to} className="group inline-flex items-center gap-1">
            {title}
            <ChevronRight size={20} className="text-faint transition-transform group-hover:translate-x-0.5" />
          </Link>
        ) : (
          title
        )}
      </h2>
      {children}
    </div>
  );
}

/** Horizontal strip with arrow buttons on devices with a mouse. */
export function Shelf({ title, to, width, children }: { title: string; to?: string; width: number; children: ReactNode[] }) {
  const ref = useRef<HTMLDivElement>(null);
  const [ends, setEnds] = useState([true, true]);
  const update = () => {
    const el = ref.current;
    if (el) setEnds([el.scrollLeft < 8, el.scrollLeft + el.clientWidth > el.scrollWidth - 8]);
  };
  useEffect(() => {
    update();
    window.addEventListener("resize", update);
    return () => window.removeEventListener("resize", update);
  }, [children.length]);
  if (!children.length) return null;
  const move = (dir: number) => ref.current?.scrollBy({ left: dir * ref.current.clientWidth * 0.85, behavior: "smooth" });
  return (
    <section className="mb-9">
      <SectionTitle title={title} to={to}>
        {!(ends[0] && ends[1]) && (
          <div className="hidden shrink-0 gap-1 md:flex">
            <IconButton icon={ChevronLeft} label={`Scroll ${title} back`} disabled={ends[0]} onClick={() => move(-1)} />
            <IconButton icon={ChevronRight} label={`Scroll ${title} forward`} disabled={ends[1]} onClick={() => move(1)} />
          </div>
        )}
      </SectionTitle>
      {/* The vertical padding leaves room for the pictures to grow. */}
      <div ref={ref} onScroll={update} className="bleed no-scrollbar -my-5 flex snap-x scroll-px-(--gutter) gap-4 overflow-x-auto py-5">
        {children.map((c, i) => (
          <div key={i} className="shrink-0 snap-start" style={{ width: width > 200 ? `min(${width}px, 68vw)` : `min(${width}px, 31vw)` }}>
            {c}
          </div>
        ))}
      </div>
    </section>
  );
}
