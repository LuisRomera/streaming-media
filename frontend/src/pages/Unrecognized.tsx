import { useQuery } from "@tanstack/react-query";
import { BadgeCheck, Check, Film, MoreHorizontal, Pencil, Search } from "lucide-react";
import { useState } from "react";
import { Link } from "react-router";
import { SectionTitle } from "../components/cards";
import { DetailsEditor, type Editable } from "../components/DetailsEditor";
import { FixMatch } from "../components/FixMatch";
import { SectionTabs } from "../components/nav";
import { Button, Empty, Failure, IconButton, linkButton, Menu, PageHeader, Picture, Spinner } from "../components/ui";
import { api, queryClient, thumb } from "../lib/api";
import { count } from "../lib/format";
import type { Category, UnknownTitle, UnrecognizedVideos } from "../lib/types";
import { attempt } from "../lib/ui";

const refresh = () => {
  for (const key of ["videos", "title", "titles", "home", "search"]) void queryClient.invalidateQueries({ queryKey: [key] });
};

/** Videos without information, and those that can't be read. */
export function Unrecognized({ category }: { category: Category }) {
  const { data, error, refetch } = useQuery({
    queryKey: ["videos", "unrecognized", category],
    queryFn: () => api.get<UnrecognizedVideos>("/videos/unrecognized", { category }),
    staleTime: 0,
  });
  const [matching, setMatching] = useState<UnknownTitle | null>(null);
  const [editing, setEditing] = useState<Editable | null>(null);
  const accept = (ids: { titles?: number[]; episodes?: number[] }) => attempt(() => api.post("/videos/unrecognized/accept", ids), "It won't be listed again").then(refresh);
  const nothing = data && !data.titles.length && !data.episodes.length && !data.unreadable.length;
  const row = "flex items-center gap-3.5 rounded-2xl bg-panel p-3";
  return (
    <>
      <SectionTabs section={`/${category}`} />
      <PageHeader title="Unrecognized" />
      {data && !data.searchable && (
        <div className="mb-6 max-w-2xl rounded-2xl bg-panel p-4 text-sm text-soft">
          <p className="mb-3">Videos are recognized with TMDB, which needs a free key. Without it nothing is looked up.</p>
          <Link to="/settings" className={linkButton}>
            Open settings
          </Link>
        </div>
      )}
      {data && data.searchable && data.pending > 0 && <p className="mb-5 text-sm text-soft">{count(data.pending, "title")} waiting to be looked up.</p>}
      {error ? (
        <Failure error={error} retry={() => void refetch()} />
      ) : !data ? (
        <Spinner />
      ) : nothing ? (
        data.searchable && (
          <Empty icon={BadgeCheck} title="Everything is recognized">
            Videos without information will appear here.
          </Empty>
        )
      ) : (
        <div className="space-y-9">
          {data.titles.length > 0 && (
            <section>
              <SectionTitle title={`Without information (${data.total.toLocaleString()})`} />
              <ul className="grid gap-3 xl:grid-cols-2">
                {data.titles.map((t) => (
                  <li key={t.id} className={row}>
                    <Picture src={t.file ? thumb(t.file, "sm") : null} icon={Film} className="aspect-video w-24 shrink-0 rounded-lg sm:w-28" />
                    <div className="min-w-0 flex-1">
                      <Link to={`/title/${t.id}`} className="block truncate text-sm font-medium hover:text-accent">
                        {t.title} {t.year > 0 && <span className="font-normal text-faint">({t.year})</span>}
                      </Link>
                      <p className="line-clamp-2 text-xs break-all text-faint" title={t.path ?? ""}>
                        {t.files > 1 ? `${count(t.files, "file")} · ` : ""}
                        {t.path}
                      </p>
                      <Button icon={Search} className="mt-2" onClick={() => setMatching(t)}>
                        Find it
                      </Button>
                    </div>
                    <Menu
                      icon={MoreHorizontal}
                      label={`Options for ${t.title}`}
                      items={[
                        { label: "Edit details", icon: Pencil, onSelect: () => setEditing({ what: "title", id: t.id }) },
                        { label: "Leave it as it is", icon: Check, onSelect: () => void accept({ titles: [t.id] }) },
                      ]}
                    />
                  </li>
                ))}
              </ul>
            </section>
          )}
          {data.episodes.length > 0 && (
            <section>
              <SectionTitle title={`Episodes that TMDB doesn't have (${data.episodes_total.toLocaleString()})`} />
              <p className="-mt-2 mb-3 text-sm text-soft">Their number may be wrong in the name of the file.</p>
              <ul className="grid gap-3 xl:grid-cols-2">
                {data.episodes.map((e) => (
                  <li key={e.id} className={row}>
                    <div className="min-w-0 flex-1">
                      <Link to={`/title/${e.title_id}`} className="block truncate text-sm font-medium hover:text-accent">
                        {e.show} · S{String(e.season).padStart(2, "0")}E{String(e.number).padStart(2, "0")}
                        {e.name ? ` ${e.name}` : ""}
                      </Link>
                      <p className="text-xs break-all text-faint">{e.path}</p>
                    </div>
                    <IconButton icon={Pencil} label="Edit details" onClick={() => setEditing({ what: "episode", id: e.id })} />
                    <IconButton icon={Check} label="Leave it as it is" onClick={() => void accept({ episodes: [e.id] })} />
                  </li>
                ))}
              </ul>
            </section>
          )}
          {data.unreadable.length > 0 && (
            <section>
              <SectionTitle title={`Files that can't be read (${data.unreadable.length.toLocaleString()})`} />
              <ul className="grid gap-3 xl:grid-cols-2">
                {data.unreadable.map((f) => (
                  <li key={f.id} className={row}>
                    <div className="min-w-0">
                      <Link to={`/title/${f.title_id}`} className="block text-sm font-medium break-all hover:text-accent">
                        {f.name}
                      </Link>
                      <p className="text-xs break-all text-faint">{f.path}</p>
                      <p className="mt-1 line-clamp-2 text-xs break-words text-danger" title={f.error}>
                        {f.error}
                      </p>
                    </div>
                  </li>
                ))}
              </ul>
            </section>
          )}
        </div>
      )}
      {matching && <FixMatch title={matching} onClose={() => setMatching(null)} onDone={refresh} />}
      {editing && <DetailsEditor of={editing} onClose={() => setEditing(null)} />}
    </>
  );
}
