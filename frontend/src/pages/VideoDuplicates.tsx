import { useQuery } from "@tanstack/react-query";
import { CopyCheck, Film, Play, Trash2 } from "lucide-react";
import { useState } from "react";
import { Link } from "react-router";
import { SectionTabs } from "../components/nav";
import { Button, cx, Empty, Failure, PageHeader, Picture, Spinner } from "../components/ui";
import { api, artwork, queryClient, thumb } from "../lib/api";
import { bytes, count, runtime } from "../lib/format";
import type { Category, VideoCopy, VideoDuplicates as Found, VideoGroup } from "../lib/types";
import { attempt, confirm, toast } from "../lib/ui";

const name = (f: VideoCopy) =>
  f.season === null
    ? [f.title, f.year ? `(${f.year})` : ""].filter(Boolean).join(" ")
    : `${f.title} · S${String(f.season).padStart(2, "0")}E${f.episode ?? ""}${f.episode_name ? ` ${f.episode_name}` : ""}`;

/** Films and episodes with several files, to choose which one stays. */
export function VideoDuplicates({ category }: { category: Category }) {
  const { data, error, refetch } = useQuery({
    queryKey: ["videos", "duplicates", category],
    queryFn: () => api.get<Found>("/videos/duplicates", { category }),
    staleTime: 0,
  });
  /** File to keep in each group, when it isn't the suggested one. */
  const [chosen, setChosen] = useState<Record<number, number>>({});
  const [busy, setBusy] = useState<number | null>(null);

  const remove = async (g: VideoGroup, keep: VideoCopy) => {
    const others = g.files.filter((f) => f !== keep);
    const yes = await confirm({
      title: `Delete ${count(others.length, "file")}?`,
      body: `“${keep.name}” stays. You can recover the others from the trash for 30 days; until then they still take up space.`,
      action: "Move to trash",
      danger: true,
    });
    if (!yes) return;
    setBusy(g.files[0].id);
    await attempt(async () => {
      const r = await api.post<{ removed: number; failed: { error: string }[] }>("/videos/duplicates/remove", {
        keep: keep.id,
        remove: others.map((f) => f.id),
      });
      if (r.removed) toast(`${count(r.removed, "file")} moved to the trash`);
      if (r.failed[0]) toast(r.failed[0].error, true);
    });
    setBusy(null);
    for (const key of ["videos", "trash", "title", "titles", "home", "search"]) void queryClient.invalidateQueries({ queryKey: [key] });
  };

  return (
    <>
      <SectionTabs section={`/${category}`} />
      <PageHeader title="Duplicates" />
      {error ? (
        <Failure error={error} retry={() => void refetch()} />
      ) : !data ? (
        <Spinner />
      ) : data.groups.length === 0 ? (
        <Empty icon={CopyCheck} title="No duplicates">
          Every one of them has a single file.
        </Empty>
      ) : (
        <>
          <p className="mb-5 text-sm text-soft">
            {count(data.copies, "extra file")} taking up {bytes(data.bytes)}
            {data.total > data.groups.length && `. Showing ${data.groups.length} of ${data.total.toLocaleString()} groups`}
          </p>
          <ul className="grid gap-3 xl:grid-cols-2">
            {data.groups.map((g) => {
              const first = g.files[0];
              const keep = g.files.find((f) => f.id === chosen[first.id]) ?? first;
              return (
                <li key={first.id} className="flex gap-4 rounded-3xl bg-panel p-3.5">
                  <Link to={`/title/${first.title_id}`} className="shrink-0" aria-label={first.title}>
                    <Picture src={first.poster ? artwork(first.poster) : thumb(first.id, "sm")} icon={Film} className="aspect-2/3 w-20 rounded-lg sm:w-24" />
                  </Link>
                  <div className="min-w-0 flex-1">
                    <h2 className="font-medium">{name(first)}</h2>
                    <p className="mb-1.5 text-xs text-faint">{g.identical ? "Exact copies: the same size and length" : `${g.files.length} versions`}</p>
                    <fieldset>
                      <legend className="sr-only">File to keep</legend>
                      {g.files.map((f) => (
                        <div key={f.id} className="flex items-start gap-1">
                          <label className={cx("flex min-w-0 flex-1 cursor-pointer items-start gap-2.5 py-1.5 text-[13px]", f !== keep && "text-soft")}>
                            <input
                              type="radio"
                              name={`keep-${first.id}`}
                              checked={f === keep}
                              onChange={() => setChosen((c) => ({ ...c, [first.id]: f.id }))}
                              className="mt-1 accent-accent"
                            />
                            <span className="min-w-0">
                              <span className="block font-medium">
                                {[f.quality ?? (f.height ? `${f.height}p` : null), f.codec?.toUpperCase(), bytes(f.size), f.duration_ms > 0 && runtime(f.duration_ms / 1000)]
                                  .filter(Boolean)
                                  .join(" · ")}
                                {f === keep && <span className="ml-2 text-xs text-accent">Keep</span>}
                              </span>
                              <span className="block text-xs break-all text-faint">{f.path}</span>
                              {f.error && <span className="block text-xs text-danger">It can't be read</span>}
                              {f.watched && <span className="block text-xs text-faint">Watched</span>}
                            </span>
                          </label>
                          <Link to={`/watch/${f.id}`} aria-label={`Play ${f.name}`} className="mt-1 rounded-full p-2 text-soft press press-icon hover:bg-ink/10 hover:text-ink">
                            <Play size={15} />
                          </Link>
                        </div>
                      ))}
                    </fieldset>
                    <Button icon={Trash2} className="mt-2" busy={busy === first.id} disabled={busy !== null || !!keep.error} onClick={() => void remove(g, keep)}>
                      {g.files.length > 2 ? "Delete the others" : "Delete the other"}
                    </Button>
                  </div>
                </li>
              );
            })}
          </ul>
        </>
      )}
    </>
  );
}
