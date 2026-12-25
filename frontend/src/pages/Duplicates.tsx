import { useQuery } from "@tanstack/react-query";
import { CopyCheck, Heart, Image, Play, Trash2 } from "lucide-react";
import { useEffect, useState } from "react";
import { SectionTabs } from "../components/nav";
import { Button, cx, Empty, Failure, PageHeader, Picture, ProgressBar, Spinner } from "../components/ui";
import { api, queryClient, thumb } from "../lib/api";
import { bytes, count, dateTimeLabel } from "../lib/format";
import type { DuplicateGroup, Duplicates as Found } from "../lib/types";
import { attempt, confirm, toast } from "../lib/ui";

const KEY = ["photos", "duplicates"];

export function Duplicates() {
  const { data, error, refetch } = useQuery({
    queryKey: KEY,
    queryFn: () => api.get<Found>("/photos/duplicates"),
    refetchInterval: (q) => (q.state.data?.running ? 1000 : false),
  });
  const { data: access } = useQuery({
    queryKey: ["photos", "writable"],
    queryFn: () => api.get<{ writable: boolean }>("/photos/writable"),
  });
  // Compares what was added since the last visit.
  const [started, setStarted] = useState(false);
  useEffect(() => {
    void attempt(async () => queryClient.setQueryData(KEY, await api.post<Found>("/photos/duplicates/scan"))).then(() => setStarted(true));
  }, []);
  /** File to keep in each group, when it isn't the suggested one. */
  const [chosen, setChosen] = useState<Record<number, number>>({});
  const [busy, setBusy] = useState(false);
  const groups = data?.groups ?? [];
  const kept = (g: DuplicateGroup) => g.files.find((f) => f.id === chosen[g.files[0].id]) ?? g.files[0];

  const remove = async (list: DuplicateGroup[]) => {
    const copies = list.reduce((n, g) => n + g.files.length - 1, 0);
    const yes = await confirm({
      title: `Delete ${count(copies, "copy", "copies")}?`,
      body: "One of each stays, with the albums and favorites of its copies. You can recover the others from the trash for 30 days; until then they still take up space.",
      action: "Move to trash",
      danger: true,
    });
    if (!yes) return;
    setBusy(true);
    let removed = 0;
    let failure: string | undefined;
    await attempt(async () => {
      for (let i = 0; i < list.length; i += 20) {
        const part = list.slice(i, i + 20).map((g) => {
          const keep = kept(g).id;
          return { keep, remove: g.files.map((f) => f.id).filter((id) => id !== keep) };
        });
        const r = await api.post<{ removed: number; failed: { id: number; error: string }[] }>("/photos/duplicates/remove", { groups: part });
        removed += r.removed;
        failure ??= r.failed[0]?.error;
      }
    });
    setBusy(false);
    if (removed) toast(`${count(removed, "copy", "copies")} moved to the trash`);
    if (failure) toast(failure, true);
    for (const key of ["trash", "photos", "photo", "photo-albums", "photo-folders", "home", "search"]) void queryClient.invalidateQueries({ queryKey: [key] });
  };

  const locked = access?.writable === false;
  return (
    <>
      <SectionTabs section="/photos" />
      <PageHeader title="Duplicates">
        {groups.length > 0 && (
          <Button icon={Trash2} busy={busy} disabled={locked} onClick={() => void remove(groups)}>
            Delete all the copies shown
          </Button>
        )}
      </PageHeader>
      {data?.running && (
        <div className="mb-6 max-w-md text-sm text-soft">
          <p className="mb-2">
            Comparing files, {data.running.done.toLocaleString()} of {data.running.total.toLocaleString()}
          </p>
          <ProgressBar value={data.running.total ? data.running.done / data.running.total : null} />
        </div>
      )}
      {locked && groups.length > 0 && (
        <p className="mb-5 max-w-2xl rounded-2xl bg-panel p-4 text-sm text-soft">
          The photo folders are read-only for the server, so copies can't be deleted from here. With Docker, set PHOTOS_MODE=rw in the .env file and start it again.
        </p>
      )}
      {error ? (
        <Failure error={error} retry={() => void refetch()} />
      ) : !data || !started ? (
        <Spinner />
      ) : groups.length === 0 ? (
        !data.running && (
          <Empty icon={CopyCheck} title="No duplicates">
            Every photo and video is stored only once. Pictures that look alike but aren't the same file don't count.
          </Empty>
        )
      ) : (
        <>
          <p className="mb-5 text-sm text-soft">
            {count(data.copies, "extra copy", "extra copies")} taking up {bytes(data.bytes)}
            {data.total > groups.length && `. Showing ${groups.length} of ${data.total.toLocaleString()} groups`}
          </p>
          <ul className="grid gap-3 xl:grid-cols-2">
            {groups.map((g) => (
              <li key={g.files[0].id} className="flex gap-4 rounded-3xl bg-panel p-3.5">
                <Picture
                  src={thumb(g.files[0].id, "sm", g.files[0].rotation)}
                  icon={g.files[0].is_video ? Play : Image}
                  className="size-24 shrink-0 rounded-lg sm:size-28"
                />
                <div className="min-w-0 flex-1">
                  <p className="mb-1.5 text-xs text-faint">
                    {[g.files[0].taken_at && dateTimeLabel(g.files[0].taken_at), `${bytes(g.size)} each`].filter(Boolean).join(" · ")}
                  </p>
                  <fieldset>
                    <legend className="sr-only">Copy to keep</legend>
                    {g.files.map((f) => {
                      const keep = f === kept(g);
                      return (
                        <label key={f.id} className={cx("flex cursor-pointer items-start gap-2.5 py-1 text-[13px]", !keep && "text-faint")}>
                          <input
                            type="radio"
                            name={`keep-${g.files[0].id}`}
                            checked={keep}
                            onChange={() => setChosen((c) => ({ ...c, [g.files[0].id]: f.id }))}
                            className="mt-1 accent-accent"
                          />
                          <span className="min-w-0 break-all">
                            {f.path}
                            {f.favorite && <Heart size={12} fill="currentColor" className="ml-1.5 inline text-accent" aria-label="Favorite" />}
                            {f.albums > 0 && <span className="ml-1.5 text-xs text-soft">in {count(f.albums, "album")}</span>}
                          </span>
                        </label>
                      );
                    })}
                  </fieldset>
                  <Button compact icon={Trash2} className="mt-2" disabled={busy || locked} onClick={() => void remove([g])}>
                    {g.files.length > 2 ? "Delete the others" : "Delete the other"}
                  </Button>
                </div>
              </li>
            ))}
          </ul>
        </>
      )}
    </>
  );
}
