import { useQuery } from "@tanstack/react-query";
import { Info, LibraryBig, ListVideo, Play, Star } from "lucide-react";
import { useState } from "react";
import { Link } from "react-router";
import { AlbumCard, PosterCard, ProgressCard, SectionTitle, Shelf } from "../components/cards";
import { cx, Empty, Failure, Picture, Spinner } from "../components/ui";
import { api, artwork, thumb } from "../lib/api";
import { count, runtime, today } from "../lib/format";
import type { Featured, Home as HomeData, Memory, Photo } from "../lib/types";

export function Home() {
  const { data, error, refetch } = useQuery({
    queryKey: ["home"],
    queryFn: () => api.get<HomeData>("/home"),
    // Progress changes while watching.
    staleTime: 0,
  });
  if (error) return <Failure error={error} retry={() => void refetch()} />;
  if (!data) return <Spinner />;
  if (Object.values(data).every((l) => l.length === 0)) {
    return (
      <Empty icon={LibraryBig} title="Your library is empty">
        <p>Choose which folders of the server contain your movies, shows, music and photos.</p>
        <Link to="/libraries" className="inline-flex h-10 items-center rounded-full bg-accent px-5 font-medium text-accent-ink hover:brightness-110">
          Add a library
        </Link>
      </Empty>
    );
  }
  return (
    <>
      <h1 className="sr-only">Home</h1>
      {data.featured.length > 0 && <Showcase titles={data.featured} />}
      <Shelf title="Continue watching" width={230}>
        {data.continue.map((i) => (
          <ProgressCard key={i.file_id} item={i} />
        ))}
      </Shelf>
      <Shelf title="Next up" width={230}>
        {data.next_up.map((i) => (
          <ProgressCard key={i.file_id} item={i} />
        ))}
      </Shelf>
      <Shelf title="My list" to="/watchlist" width={136}>
        {(data.watchlist ?? []).map((i) => (
          <PosterCard key={i.id} item={i} />
        ))}
      </Shelf>
      <Memories />
      <Shelf title="Recent movies" to="/movies" width={136}>
        {data.movies.map((i) => (
          <PosterCard key={i.id} item={i} />
        ))}
      </Shelf>
      <Shelf title="Recent TV shows" to="/shows" width={136}>
        {data.shows.map((i) => (
          <PosterCard key={i.id} item={i} />
        ))}
      </Shelf>
      <Shelf title="Recent documentaries" to="/documentaries" width={136}>
        {data.documentaries.map((i) => (
          <PosterCard key={i.id} item={i} />
        ))}
      </Shelf>
      {data.photos.length > 0 && <PhotoWall photos={data.photos} />}
      <Shelf title="Recent albums" to="/music" width={136}>
        {data.albums.map((a) => (
          <AlbumCard key={a.id} item={a} />
        ))}
      </Shelf>
    </>
  );
}

const LINK = "inline-flex h-10 items-center gap-2 rounded-full px-5 text-sm font-medium transition-colors";

/** Today's selection, over the picture of the chosen title. */
function Showcase({ titles }: { titles: Featured[] }) {
  const [chosen, setChosen] = useState(0);
  const t = titles[chosen] ?? titles[0];
  const show = t.kind === "show";
  return (
    <section
      aria-label="Today's selection"
      className="bleed relative isolate -mt-[calc(var(--header)+1.5rem)] mb-6 flex min-h-[min(56dvh,500px)] flex-col justify-end pt-28 pb-6"
    >
      <Backdrop key={t.id} src={artwork(t.backdrop)} />
      <div className="flex flex-col gap-8 lg:flex-row lg:items-end lg:justify-between">
        <div key={t.id} className="fade-in min-w-0 max-w-2xl">
          <h2 className={cx("display text-balance", t.title.length > 30 ? "text-2xl md:text-3xl" : "text-3xl md:text-[40px]")}>{t.title}</h2>
          <p className="mt-2.5 flex flex-wrap items-center gap-x-4 gap-y-1 text-[13px]">
            {t.rating > 0 && (
              <span className="flex items-center gap-1.5">
                <Star size={15} fill="currentColor" className="text-accent" />
                {t.rating.toFixed(1)}
              </span>
            )}
            {t.year > 0 && <span>{t.year}</span>}
            {show ? <span>{count(t.total, "episode")}</span> : t.runtime ? <span>{runtime(t.runtime * 60)}</span> : null}
            <span className="text-soft">{t.genres.slice(0, 3).join(", ")}</span>
          </p>
          <p className="mt-3 line-clamp-2 max-w-xl text-sm leading-relaxed text-soft">{t.overview}</p>
          <div className="mt-5 flex flex-wrap gap-2.5">
            {!show && t.file_id !== null && (
              <Link to={`/watch/${t.file_id}`} className={cx(LINK, "bg-accent text-accent-ink hover:brightness-110")}>
                <Play size={18} fill="currentColor" /> Play
              </Link>
            )}
            <Link to={`/title/${t.id}`} className={cx(LINK, show ? "bg-accent text-accent-ink hover:brightness-110" : "bg-ink/15 hover:bg-ink/25")}>
              {show ? <ListVideo size={19} /> : <Info size={19} />} {show ? "Episodes" : "Details"}
            </Link>
          </div>
        </div>
        {titles.length > 1 && (
          <div role="group" aria-label="Choose a title" className="no-scrollbar -m-1 flex shrink-0 gap-2.5 overflow-x-auto p-1">
            {titles.map((x, i) => (
              <button
                key={x.id}
                type="button"
                aria-label={x.title}
                aria-pressed={i === chosen}
                onClick={() => setChosen(i)}
                className={cx(
                  "w-11 shrink-0 overflow-hidden rounded-md transition-opacity md:w-13",
                  i === chosen ? "ring-2 ring-accent" : "opacity-60 hover:opacity-100",
                )}
              >
                <Picture src={x.poster && artwork(x.poster)} icon={Play} className="aspect-2/3" />
              </button>
            ))}
          </div>
        )}
      </div>
    </section>
  );
}

/** Picture behind a header, darkened where the text goes and melting into the page. */
export function Backdrop({ src }: { src: string }) {
  return (
    <div className="fade-in pointer-events-none absolute inset-0 -z-10 overflow-hidden">
      <img src={src} alt="" className="size-full object-cover object-[60%_20%]" />
      <div className="absolute inset-0 bg-linear-to-t from-bg via-bg/50 to-transparent max-sm:via-bg/75" />
      <div className="absolute inset-0 bg-linear-to-r from-bg/75 via-bg/20 to-transparent" />
    </div>
  );
}

/** Photos of this day in earlier years. */
function Memories() {
  const date = today();
  const { data } = useQuery({
    queryKey: ["photos", "memories", date],
    queryFn: () => api.get<Memory[]>("/photos/memories", { date }),
  });
  const year = Number(date.slice(0, 4));
  return (
    <Shelf title="On this day" to="/photos/memories" width={230}>
      {(data ?? []).map((m) => (
        <Link key={m.year} to="/photos/memories" className="group relative block overflow-hidden rounded-lg">
          <Picture
            src={thumb(m.items[0].id, "md", m.items[0].r)}
            icon={Play}
            className="aspect-4/3 transition-transform duration-500 ease-out group-hover:scale-[1.03]"
          />
          <span className="absolute inset-x-0 bottom-0 bg-linear-to-t from-black/80 to-transparent px-3 pt-10 pb-2.5 text-white">
            <span className="display block text-lg">{m.year}</span>
            <span className="block text-xs">
              {count(year - m.year, "year")} ago · {count(m.count, "item")}
            </span>
          </span>
        </Link>
      ))}
    </Shelf>
  );
}

function PhotoWall({ photos }: { photos: Photo[] }) {
  const shown = photos.slice(0, 24);
  return (
    <section className="mb-6">
      <SectionTitle title="Latest photos" to="/photos" />
      <div className="grid grid-cols-4 gap-1.5 md:grid-cols-8 xl:grid-cols-12">
        {shown.map((p, i) => (
          <Link
            key={p.id}
            to={`/photos?photo=${i}`}
            aria-label={p.v ? "Open video" : "Open photo"}
            className={cx("group relative aspect-square overflow-hidden rounded-md", i >= 8 && "max-md:hidden", i >= 16 && "max-xl:hidden")}
          >
            <Picture
              src={thumb(p.id, "sm", p.r)}
              icon={Play}
              className="size-full transition-transform duration-500 ease-out group-hover:scale-[1.03]"
            />
            {p.v && (
              <span className="absolute top-1.5 right-1.5 rounded-full bg-black/60 p-1">
                <Play size={10} fill="currentColor" />
              </span>
            )}
          </Link>
        ))}
      </div>
    </section>
  );
}
