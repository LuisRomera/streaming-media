import { useQuery } from "@tanstack/react-query";
import {
  Bookmark,
  Check,
  Clapperboard,
  ImageUp,
  MoreHorizontal,
  Pencil,
  Play,
  RefreshCw,
  RotateCcw,
  Search,
  Star,
  User,
} from "lucide-react";
import { SectionTitle } from "../components/cards";
import { useAmbientImage } from "../lib/ambient";
import { Backdrop } from "./Home";
import { useMemo, useRef, useState } from "react";
import { Link, useNavigate, useParams } from "react-router";
import { Button, cx, Empty, Failure, Field, IconButton, inputClass, Menu, Modal, Picture, Select, Spinner, Tabs } from "../components/ui";
import { api, ApiError, artwork, queryClient, thumb } from "../lib/api";
import { bytes, clock, count, episodeCode, language, runtime, shortDate } from "../lib/format";
import type { Episode, Title, TitleFile } from "../lib/types";
import { attempt } from "../lib/ui";

const invalidate = () =>
  queryClient.invalidateQueries({ predicate: (q) => ["title", "titles", "home", "genres", "search"].includes(String(q.queryKey[0])) });

/** The file to play: the one in progress, else the largest (they come sorted by size). */
const pick = (files: TitleFile[]) => files.find((f) => f.position_ms > 0) ?? files[0];

export function TitleDetail() {
  const id = Number(useParams().id);
  const navigate = useNavigate();
  const [dialog, setDialog] = useState<"match" | "edit" | null>(null);
  const upload = useRef<HTMLInputElement>(null);
  const [busy, setBusy] = useState(false);
  const { data: t, error, refetch } = useQuery({
    queryKey: ["title", id],
    queryFn: () => api.get<Title>(`/titles/${id}`),
    staleTime: 0,
  });

  const byEpisode = useMemo(() => {
    const map = new Map<number, TitleFile[]>();
    t?.files.forEach((f) => f.episode_id !== null && map.set(f.episode_id, [...(map.get(f.episode_id) ?? []), f]));
    return map;
  }, [t]);

  useAmbientImage(t && (t.backdrop ?? t.poster) ? artwork((t.backdrop ?? t.poster)!) : null);

  if (error)
    return error instanceof ApiError && error.status === 404 ? (
      <Empty icon={Clapperboard} title="This title is no longer in the library" />
    ) : (
      <Failure error={error} retry={() => void refetch()} />
    );
  if (!t) return <Spinner />;

  const show = t.kind === "show";
  // Specials don't take part in "what's next".
  const ordered = t.episodes.filter((e) => e.season > 0).concat(t.episodes.filter((e) => e.season === 0));
  const nextEpisode =
    ordered.find((e) => byEpisode.get(e.id)?.some((f) => f.position_ms > 0)) ??
    ordered.find((e) => !byEpisode.get(e.id)?.some((f) => f.watched)) ??
    ordered[0];
  const file = show ? nextEpisode && pick(byEpisode.get(nextEpisode.id) ?? []) : pick(t.files);
  const watched = t.files.length > 0 && t.files.every((f) => f.watched);
  const resume = !!file && file.position_ms > 0;
  const minutes = t.runtime ?? (!show && file ? file.duration_ms / 60_000 : 0);

  const mark = (body: { watched: boolean; season?: number; episode_id?: number }) =>
    attempt(() => api.post(`/titles/${id}/watched`, body)).then(invalidate);
  const refresh = async () => {
    setBusy(true);
    await attempt(() => api.post(`/titles/${id}/refresh`), "Metadata updated");
    setBusy(false);
    void invalidate();
  };

  return (
    <article>
      <header
        className={cx(
          "bleed-full relative isolate -mt-[calc(var(--header)+2rem)] flex flex-col justify-end pt-28 pb-8",
          t.backdrop ? "min-h-[min(68dvh,640px)] max-sm:pt-[34dvh]" : "pt-20",
        )}
      >
        {t.backdrop && <Backdrop src={artwork(t.backdrop)} />}
        <div className="flex flex-col gap-5 sm:flex-row sm:items-end sm:gap-8">
        <Picture
          src={t.poster ? artwork(t.poster) : t.files[0] ? thumb(t.files[0].id, "md") : null}
          alt={`Poster of ${t.title}`}
          icon={Clapperboard}
          className={cx("aspect-2/3 w-32 shrink-0 rounded-2xl shadow-2xl shadow-black/60 sm:w-44 lg:w-56", t.backdrop && "max-sm:hidden")}
        />
        <div className="min-w-0 max-w-3xl flex-1">
          <h1 className={cx("display text-balance", t.title.length > 30 ? "text-3xl md:text-[40px]" : "text-[36px] md:text-[56px]")}>{t.title}</h1>
          {t.original_title && t.original_title !== t.title && <p className="mt-1 text-sm text-faint">{t.original_title}</p>}
          <p className="mt-3 flex flex-wrap items-center gap-x-4 gap-y-1 text-sm font-medium">
            {t.rating > 0 && (
              <span className="flex items-center gap-1.5">
                <Star size={15} fill="currentColor" className="text-accent" />
                {t.rating.toFixed(1)}
              </span>
            )}
            {t.year > 0 && <span>{t.year}</span>}
            {minutes > 0 && <span>{runtime(minutes * 60)}</span>}
            {show && <span>{count(t.episodes.length, "episode")}</span>}
            {t.certification && <span className="rounded-md bg-ink/15 px-2 text-xs leading-6">{t.certification}</span>}
          </p>
          {t.genres.length > 0 && (
            <p className="mt-3 flex flex-wrap gap-1.5 text-xs">
              {t.genres.map((g) => (
                <Link key={g} to={`/${t.category}?genre=${encodeURIComponent(g)}`} className="rounded-full bg-ink/10 px-3 py-1 hover:bg-ink/20">
                  {g}
                </Link>
              ))}
            </p>
          )}
          <div className="mt-6 flex flex-wrap items-center gap-2.5">
            {file && (
              <Button variant="primary" icon={Play} onClick={() => void navigate(`/watch/${file.id}`)} className="h-12 px-7 text-[15px] [&_svg]:fill-current">
                {resume ? `Resume from ${clock(file.position_ms / 1000)}` : "Play"}
                {show && nextEpisode && ` ${episodeCode(nextEpisode.season, nextEpisode.number)}`}
              </Button>
            )}
            {resume && (
              <Button icon={RotateCcw} className="h-12 px-5" onClick={() => void navigate(`/watch/${file.id}?start=0`)}>
                Start over
              </Button>
            )}
            <IconButton
              icon={Bookmark}
              label={t.watchlist ? "Remove from my list" : "Add to my list"}
              active={t.watchlist}
              className={cx("glass flat size-12 text-ink", t.watchlist && "[&_svg]:fill-current")}
              onClick={() =>
                void attempt(
                  () => api.put(`/titles/${id}/watchlist`, { listed: !t.watchlist }),
                  t.watchlist ? "Removed from my list" : "Added to my list",
                ).then(invalidate)
              }
            />
            <IconButton
              icon={Check}
              label={watched ? "Mark as unwatched" : "Mark as watched"}
              active={watched}
              className="glass flat size-12 text-ink"
              onClick={() => void mark({ watched: !watched })}
            />
            <Menu
              icon={busy ? RefreshCw : MoreHorizontal}
              label="More options"
              className="glass flat size-12 text-ink"
              items={[
                { label: "Fix match", icon: Search, onSelect: () => setDialog("match") },
                { label: "Edit details", icon: Pencil, onSelect: () => setDialog("edit") },
                { label: "Change poster", icon: ImageUp, onSelect: () => upload.current?.click() },
                { label: "Refresh metadata", icon: RefreshCw, onSelect: () => void refresh() },
              ]}
            />
            <input
              ref={upload}
              type="file"
              accept="image/*"
              hidden
              onChange={(e) => {
                const f = e.target.files?.[0];
                if (f) void attempt(() => api.put(`/titles/${id}/poster`, f), "Poster updated").then(invalidate);
                e.target.value = "";
              }}
            />
          </div>
          {t.tagline && <p className="mt-4 text-sm text-soft italic">{t.tagline}</p>}
          {t.overview && <p className="mt-3 max-w-2xl text-[15px] leading-relaxed text-ink/80">{t.overview}</p>}
        </div>
        </div>
      </header>

      {show && <Episodes title={t} files={byEpisode} mark={mark} />}

      {t.cast.length > 0 && (
        <section className="mt-9">
          <SectionTitle title="Cast" />
          <ul className="bleed no-scrollbar flex gap-4 overflow-x-auto">
            {t.cast.map((c, i) => (
              <li key={i} className="w-20 shrink-0 text-center text-xs leading-[17px] md:w-22">
                <Picture src={c.photo && artwork(c.photo)} icon={User} className="mb-2 aspect-square rounded-full" />
                <div className="line-clamp-2">{c.name}</div>
                <div className="line-clamp-2 text-faint">{c.role}</div>
              </li>
            ))}
          </ul>
        </section>
      )}
      {!show && <Files files={t.files} />}
      {dialog === "match" && <FixMatch title={t} onClose={() => setDialog(null)} />}
      {dialog === "edit" && <Edit title={t} onClose={() => setDialog(null)} />}
    </article>
  );
}

function describe(f: TitleFile): string {
  const video = f.streams.find((s) => s.kind === "video");
  const audio = [...new Set(f.streams.filter((s) => s.kind === "audio").map((s) => language(s.language)).filter(Boolean))];
  return [
    f.quality,
    video && `${video.codec.toUpperCase()}${video.hdr ? " HDR" : ""}`,
    f.duration_ms > 0 && runtime(f.duration_ms / 1000),
    bytes(f.size),
    audio.join(", "),
  ]
    .filter(Boolean)
    .join(" · ");
}

function Files({ files }: { files: TitleFile[] }) {
  return (
    <section className="mt-9">
      <SectionTitle title={files.length > 1 ? "Versions" : "File"} />
      <ul className="grid gap-3 text-[13px] text-faint lg:grid-cols-2">
      {files.map((f) => (
        <li key={f.id} className="space-y-1 rounded-2xl bg-panel px-4 py-3">
          {files.length > 1 ? (
            <Link to={`/watch/${f.id}`} className="text-sm font-medium text-ink hover:text-accent">
              {describe(f)}
            </Link>
          ) : (
            <span className="text-sm font-medium text-ink">{describe(f)}</span>
          )}
          <div className="break-all">{f.path}</div>
          {f.error && <div className="text-danger">This file could not be read: {f.error}</div>}
        </li>
      ))}
      </ul>
    </section>
  );
}

function Episodes({
  title,
  files,
  mark,
}: {
  title: Title;
  files: Map<number, TitleFile[]>;
  mark: (b: { watched: boolean; season?: number; episode_id?: number }) => Promise<unknown>;
}) {
  const seasons = [...new Set(title.episodes.map((e) => e.season))].sort((a, b) => (a || 1e4) - (b || 1e4));
  const current = title.episodes.find((e) => e.season > 0 && !files.get(e.id)?.some((f) => f.watched))?.season ?? seasons[0];
  const [chosen, setChosen] = useState<number | null>(null);
  const season = chosen !== null && seasons.includes(chosen) ? chosen : current;
  const names = seasons.map((s): [string, string] => [String(s), s === 0 ? "Specials" : `Season ${s}`]);
  const info = title.seasons.find((s) => s.number === season);
  const list = title.episodes.filter((e) => e.season === season);
  const allWatched = list.every((e) => files.get(e.id)?.some((f) => f.watched));
  return (
    <section className="mt-6">
      <div className="mb-5 flex flex-wrap items-center justify-between gap-3">
        {seasons.length > 5 ? (
          <Select label="Season" value={String(season)} onChange={(v) => setChosen(Number(v))} options={names} />
        ) : (
          <Tabs value={String(season)} onChange={(v) => setChosen(Number(v))} tabs={names} />
        )}
        <Button variant="ghost" icon={Check} onClick={() => void mark({ watched: !allWatched, season })}>
          {allWatched ? "Mark unwatched" : "Mark watched"}
        </Button>
      </div>
      {info?.overview && <p className="mb-5 max-w-3xl text-sm text-soft">{info.overview}</p>}
      <ul className="grid grid-cols-[repeat(auto-fill,minmax(min(100%,13rem),1fr))] gap-x-4 gap-y-6">
        {list.map((e) => (
          <EpisodeRow key={e.id} e={e} files={files.get(e.id) ?? []} mark={mark} />
        ))}
      </ul>
    </section>
  );
}

function EpisodeRow({
  e,
  files,
  mark,
}: {
  e: Episode;
  files: TitleFile[];
  mark: (b: { watched: boolean; episode_id: number }) => Promise<unknown>;
}) {
  const file = pick(files);
  if (!file) return null;
  const watched = files.some((f) => f.watched);
  return (
    <li className="group flex min-w-0 flex-col">
      <Link to={`/watch/${file.id}`} aria-label={`Play episode ${e.number}`} className="relative block overflow-hidden rounded-lg">
        <Picture
          src={e.still ? artwork(e.still) : thumb(file.id, "md")}
          icon={Clapperboard}
          className={cx("aspect-video transition-transform duration-500 ease-out group-hover:scale-[1.03]", watched && "opacity-55")}
        />
        <span className="absolute inset-0 flex items-center justify-center bg-black/35 opacity-0 transition-opacity group-hover:opacity-100">
          <Play className="size-7 fill-white text-white" />
        </span>
        {file.position_ms > 0 && file.duration_ms > 0 && (
          <span className="absolute bottom-0 left-0 h-1 bg-accent" style={{ width: `${(file.position_ms / file.duration_ms) * 100}%` }} />
        )}
      </Link>
      <div className="mt-2.5 flex items-start gap-2">
        <div className="min-w-0 flex-1">
          <h3 className={cx("text-[13px] font-medium", watched && "text-soft")}>
            {e.number}. {e.name ?? `Episode ${e.number}`}
          </h3>
          <p className="mt-0.5 text-xs text-faint">
            {[
              e.air_date && shortDate(e.air_date),
              file.duration_ms > 0 ? runtime(file.duration_ms / 1000) : e.runtime && `${e.runtime} min`,
              file.quality,
            ]
              .filter(Boolean)
              .join(" · ")}
          </p>
        </div>
        <IconButton
          icon={Check}
          label={watched ? "Mark as unwatched" : "Mark as watched"}
          active={watched}
          className="-mr-2"
          onClick={() => void mark({ watched: !watched, episode_id: e.id })}
        />
      </div>
      {e.overview && (
        <p className="mt-1 line-clamp-2 text-xs leading-relaxed text-soft" title={e.overview}>
          {e.overview}
        </p>
      )}
      {file.error && <p className="mt-2 text-[13px] text-danger">This file could not be read</p>}
    </li>
  );
}

interface Candidate {
  tmdb_id: number;
  title: string;
  original_title: string;
  year: number | null;
  overview: string;
  poster_url: string | null;
}

function FixMatch({ title, onClose }: { title: Title; onClose: () => void }) {
  const [q, setQ] = useState(title.parsed_title);
  const [year, setYear] = useState(title.parsed_year ? String(title.parsed_year) : "");
  const [search, setSearch] = useState({ q: title.parsed_title, year: year });
  const [applying, setApplying] = useState<number | null>(null);
  const { data, error, isFetching } = useQuery({
    queryKey: ["match", title.id, search],
    queryFn: () => api.get<Candidate[]>(`/titles/${title.id}/match`, search),
    enabled: search.q !== "",
  });
  const apply = async (c: Candidate) => {
    setApplying(c.tmdb_id);
    const ok = await attempt(() => api.post(`/titles/${title.id}/match`, { tmdb_id: c.tmdb_id }), `Matched to ${c.title}`);
    setApplying(null);
    if (ok) {
      void invalidate();
      onClose();
    }
  };
  return (
    <Modal title="Fix match" onClose={onClose} wide>
      <p className="mb-3 text-xs break-all text-faint">{title.files[0]?.path}</p>
      <form
        className="mb-4 flex gap-2"
        onSubmit={(e) => {
          e.preventDefault();
          setSearch({ q: q.trim(), year: /^\d{4}$/.test(year) ? year : "" });
        }}
      >
        <input aria-label="Title" value={q} onChange={(e) => setQ(e.target.value)} className={inputClass} />
        <input
          aria-label="Year"
          placeholder="Year"
          inputMode="numeric"
          value={year}
          onChange={(e) => setYear(e.target.value)}
          className={cx(inputClass, "max-w-20")}
        />
        <Button type="submit" icon={Search} busy={isFetching}>
          Search
        </Button>
      </form>
      {error ? (
        <Failure error={error} />
      ) : (
        <ul className="min-h-48">
          {data?.map((c) => (
            <li key={c.tmdb_id}>
              <button
                type="button"
                disabled={applying !== null}
                onClick={() => void apply(c)}
                className={cx("flex w-full gap-4 rounded-xl p-2 text-left hover:bg-raised disabled:opacity-50", applying === c.tmdb_id && "animate-pulse")}
              >
                <Picture src={c.poster_url} icon={Clapperboard} className="aspect-2/3 w-14 shrink-0 rounded-md" />
                <span className="min-w-0 text-sm">
                  <span className="block font-medium">
                    {c.title} {c.year && <span className="font-normal text-faint">({c.year})</span>}
                  </span>
                  <span className="mt-1 line-clamp-3 text-xs text-soft">{c.overview}</span>
                </span>
              </button>
            </li>
          ))}
          {data?.length === 0 && <li className="py-12 text-center text-sm text-faint">No results. Try the original title or remove the year.</li>}
        </ul>
      )}
    </Modal>
  );
}

function Edit({ title, onClose }: { title: Title; onClose: () => void }) {
  const [form, setForm] = useState({
    title: title.title,
    year: title.year ? String(title.year) : "",
    rating: title.rating ? String(Math.round(title.rating * 10) / 10) : "",
    certification: title.certification ?? "",
    genres: title.genres.join(", "),
    tagline: title.tagline ?? "",
    overview: title.overview ?? "",
  });
  const [busy, setBusy] = useState(false);
  const bind = (k: keyof typeof form) => ({
    value: form[k],
    onChange: (e: { target: { value: string } }) => setForm({ ...form, [k]: e.target.value }),
  });
  const save = async () => {
    setBusy(true);
    const ok = await attempt(
      () =>
        api.patch(`/titles/${title.id}`, {
          ...form,
          year: parseInt(form.year, 10) || null,
          rating: parseFloat(form.rating.replace(",", ".")) || null,
          genres: form.genres.split(","),
        }),
      "Saved",
    );
    setBusy(false);
    if (ok) {
      void invalidate();
      onClose();
    }
  };
  return (
    <Modal
      title="Edit details"
      onClose={onClose}
      footer={
        <>
          <Button variant="ghost" onClick={onClose}>
            Cancel
          </Button>
          <Button variant="primary" busy={busy} disabled={!form.title.trim()} onClick={() => void save()}>
            Save
          </Button>
        </>
      }
    >
      <div className="space-y-4">
        <Field label="Title" {...bind("title")} />
        <div className="grid grid-cols-3 gap-3">
          <Field label="Year" inputMode="numeric" {...bind("year")} />
          <Field label="Rating" inputMode="decimal" {...bind("rating")} />
          <Field label="Certification" {...bind("certification")} />
        </div>
        <Field label="Genres, separated by commas" {...bind("genres")} />
        <Field label="Tagline" {...bind("tagline")} />
        <label className="block text-sm">
          <span className="mb-1.5 block text-soft">Overview</span>
          <textarea rows={5} className={inputClass} {...bind("overview")} />
        </label>
        <p className="text-xs text-faint">Edited titles are not changed by automatic metadata updates.</p>
      </div>
    </Modal>
  );
}
