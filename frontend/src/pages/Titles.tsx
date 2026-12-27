import { useQuery } from "@tanstack/react-query";
import { ArrowDownWideNarrow, Clapperboard, EyeOff } from "lucide-react";
import { Link, useSearchParams } from "react-router";
import { POSTER_HEIGHT, PosterCard } from "../components/cards";
import { SectionTabs } from "../components/nav";
import { VirtualGrid } from "../components/scroll";
import { UploadButton } from "../components/UploadDialog";
import { Empty, Failure, PageHeader, Select, Spinner, Toggle } from "../components/ui";
import { api } from "../lib/api";
import { usePages } from "../lib/pages";
import type { Card, Category } from "../lib/types";

const NAMES: Record<Category, string> = { movies: "Movies", shows: "TV shows", documentaries: "Documentaries" };

export function Titles({ category }: { category: Category }) {
  const [params, setParams] = useSearchParams();
  const sort = params.get("sort") ?? "title";
  const genre = params.get("genre") ?? "";
  const unwatched = params.has("unwatched");
  const set = (k: string, v: string) =>
    setParams((p) => (v ? p.set(k, v) : p.delete(k), p), { replace: true });
  const { items, more, error, isPending, refetch, total } = usePages<Card>(
    ["titles", category, sort, genre, unwatched],
    "/titles",
    { category, sort, genre, unwatched },
  );
  const { data: genres } = useQuery({
    queryKey: ["genres", category],
    queryFn: () => api.get<string[]>("/titles/genres", { category }),
  });
  return (
    <>
      <SectionTabs section={`/${category}`} />
      <PageHeader
        title={
          <>
            {NAMES[category]}
            {total ? <span className="ml-2.5 text-base font-normal text-faint">{total.toLocaleString()}</span> : null}
          </>
        }
      >
        {genres && genres.length > 0 && (
          <Select
            label="Genre"
            value={genre}
            neutral=""
            onChange={(v) => set("genre", v)}
            options={[["", "All genres"], ...genres.map((g): [string, string] => [g, g])]}
          />
        )}
        <Toggle label="Unwatched" icon={EyeOff} checked={unwatched} onChange={(v) => set("unwatched", v ? "1" : "")} />
        <Select
          label="Sort by"
          icon={ArrowDownWideNarrow}
          value={sort}
          onChange={(v) => set("sort", v)}
          options={[
            ["title", "Title"],
            ["added", "Recently added"],
            ["year", "Year"],
            ["rating", "Rating"],
          ]}
        />
        <UploadButton kind={category} />
      </PageHeader>
      {error ? (
        <Failure error={error} retry={() => void refetch()} />
      ) : isPending ? (
        <Spinner />
      ) : items.length === 0 ? (
        genre || unwatched ? (
          <Empty icon={Clapperboard} title="Nothing matches these filters" />
        ) : (
          <Empty icon={Clapperboard} title={`No ${NAMES[category].replace(/^[MD]/, (c) => c.toLowerCase())} yet`}>
            <p>Add a library and point it to the folder where they are stored.</p>
            <Link to="/libraries" className="inline-block text-accent hover:underline">
              Manage libraries
            </Link>
          </Empty>
        )
      ) : (
        <VirtualGrid
          items={items}
          minWidth={130}
          gap={16}
          height={POSTER_HEIGHT}
          itemKey={(i) => i.id}
          onEnd={more}
          render={(i) => <PosterCard item={i} />}
        />
      )}
    </>
  );
}
