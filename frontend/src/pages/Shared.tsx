import { useQuery } from "@tanstack/react-query";
import { ChevronLeft, ChevronRight, ImageOff, Images, Play, X } from "lucide-react";
import { useCallback, useEffect, useRef, useState } from "react";
import { useParams } from "react-router";
import { Empty, Failure, IconButton, Picture, Spinner } from "../components/ui";
import { api, ApiError } from "../lib/api";
import { count, shortDate } from "../lib/format";
import { turned } from "../lib/rotation";
import type { Photo } from "../lib/types";

interface Album {
  name: string;
  expires_at: string;
  items: Omit<Photo, "f">[];
}

/** An album opened with a link, by someone without an account. */
export function Shared() {
  const { token = "" } = useParams();
  const { data, error, refetch } = useQuery({
    queryKey: ["shared", token],
    queryFn: () => api.get<Album>(`/shared/${encodeURIComponent(token)}`),
  });
  const [open, setOpen] = useState<number | null>(null);
  useEffect(() => {
    if (data) document.title = data.name;
  }, [data]);
  if (error)
    return error instanceof ApiError && error.status === 404 ? (
      <Empty icon={ImageOff} title="This link no longer works">
        It expired or was removed. Ask whoever sent it for a new one.
      </Empty>
    ) : (
      <Failure error={error} retry={() => void refetch()} />
    );
  if (!data) return <Spinner />;
  const thumb = (p: Album["items"][number], size: string) => `/api/shared/${token}/thumb/${p.id}/${size}?r=${p.r}`;
  return (
    <div className="h-full overflow-y-auto">
      <main className="mx-auto max-w-6xl px-4 py-8 md:px-8">
        <header className="mb-6">
          <h1 className="display text-2xl break-words md:text-[34px]">{data.name}</h1>
          <p className="mt-1.5 text-sm text-faint">
            {count(data.items.length, "item")} · Available until {shortDate(new Date(data.expires_at).getTime())}
          </p>
        </header>
        {data.items.length === 0 && <Empty icon={Images} title="This album is empty" />}
        <ul className="grid grid-cols-3 gap-1 sm:grid-cols-4 lg:grid-cols-6">
          {data.items.map((p, i) => (
            <li key={p.id} className="relative aspect-square [contain-intrinsic-size:200px] [content-visibility:auto]">
              <button type="button" aria-label={`${p.v ? "Video" : "Photo"} ${i + 1}`} className="block size-full" onClick={() => setOpen(i)}>
                <Picture src={thumb(p, "md")} icon={p.v ? Play : Images} className="size-full rounded-md" />
              </button>
              {p.v && (
                <span className="pointer-events-none absolute top-1.5 right-1.5 rounded-full bg-black/60 p-1.5 text-white">
                  <Play size={10} fill="currentColor" />
                </span>
              )}
            </li>
          ))}
        </ul>
      </main>
      {open !== null && data.items[open] && (
        <Viewer
          key={data.items[open].id}
          item={data.items[open]}
          image={thumb(data.items[open], "lg")}
          video={`/api/shared/${token}/video/${data.items[open].id}`}
          onClose={() => setOpen(null)}
          onStep={(d) => setOpen((i) => Math.min(data.items.length - 1, Math.max(0, (i ?? 0) + d)))}
          first={open === 0}
          last={open === data.items.length - 1}
        />
      )}
    </div>
  );
}

function Viewer({
  item,
  image,
  video,
  first,
  last,
  onClose,
  onStep,
}: {
  item: Album["items"][number];
  image: string;
  video: string;
  first: boolean;
  last: boolean;
  onClose: () => void;
  onStep: (by: number) => void;
}) {
  const root = useRef<HTMLDivElement>(null);
  const touch = useRef<{ x: number; y: number } | null>(null);
  const [failed, setFailed] = useState(false);
  useEffect(() => root.current?.focus(), []);
  const key = useCallback(
    (e: KeyboardEvent) => {
      if (e.key === "Escape") onClose();
      else if (e.key === "ArrowRight") onStep(1);
      else if (e.key === "ArrowLeft") onStep(-1);
    },
    [onClose, onStep],
  );
  useEffect(() => {
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, [key]);
  const arrow = "absolute top-1/2 -translate-y-1/2 rounded-full bg-black/50 text-white";
  return (
    <div
      ref={root}
      tabIndex={-1}
      role="dialog"
      aria-label="Viewer"
      className="fixed inset-0 z-40 bg-black outline-none"
      onTouchStart={(e) => (touch.current = e.touches.length === 1 ? { x: e.touches[0].clientX, y: e.touches[0].clientY } : null)}
      onTouchEnd={(e) => {
        if (!touch.current || (e.target as HTMLElement).closest("video")) return;
        const [dx, dy] = [e.changedTouches[0].clientX - touch.current.x, e.changedTouches[0].clientY - touch.current.y];
        if (Math.abs(dx) > 60 && Math.abs(dx) > Math.abs(dy)) onStep(dx < 0 ? 1 : -1);
        else if (dy > 110) onClose();
      }}
    >
      {item.v && !failed ? (
        <div className="absolute inset-0" style={{ containerType: "size" }}>
          <video src={video} controls autoPlay playsInline className="size-full object-contain" style={turned(item.r)} onError={() => setFailed(true)} />
        </div>
      ) : (
        <img src={image} alt="" className="absolute inset-0 size-full object-contain" />
      )}
      {failed && <p className="absolute inset-x-0 bottom-10 text-center text-sm text-white">This browser can't play this video.</p>}
      <IconButton icon={X} label="Close" className="absolute top-3 left-3 bg-black/50 text-white" onClick={onClose} />
      {!first && <IconButton icon={ChevronLeft} label="Previous" className={`${arrow} left-3`} onClick={() => onStep(-1)} />}
      {!last && <IconButton icon={ChevronRight} label="Next" className={`${arrow} right-3`} onClick={() => onStep(1)} />}
    </div>
  );
}
