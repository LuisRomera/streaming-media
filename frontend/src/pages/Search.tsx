import { useQuery } from "@tanstack/react-query";
import { Image, SearchX } from "lucide-react";
import { useState } from "react";
import { useSearchParams } from "react-router";
import { AlbumCard, ArtistCard, PosterCard, SectionTitle, Shelf } from "../components/cards";
import { TrackList } from "../components/tracks";
import { Empty, Failure, PageHeader, Picture, Spinner } from "../components/ui";
import { api, thumb } from "../lib/api";
import { Lightbox } from "../components/Lightbox";
import type { LoadedSource } from "../lib/photos";
import { startSlideshow } from "../lib/slideshow";
import type { Album, Artist, Card, Photo, Track } from "../lib/types";

interface Results {
  titles: Card[];
  artists: Artist[];
  albums: Album[];
  tracks: Track[];
  photos: Photo[];
}

export function Search() {
  const [params] = useSearchParams();
  const q = params.get("q") ?? "";
  const [open, setOpen] = useState<number | null>(null);
  const { data, error, refetch } = useQuery({
    queryKey: ["search", q],
    queryFn: ({ signal }) => api.get<Results>("/search", { q }, signal),
    placeholderData: (d) => d,
  });
  if (error) return <Failure error={error} retry={() => void refetch()} />;
  if (!data) return <Spinner />;
  if (Object.values(data).every((l) => l.length === 0))
    return (
      <Empty icon={SearchX} title={q ? `No results for “${q}”` : "Type something to search"}>
        {q && "Check the spelling or try fewer words."}
      </Empty>
    );
  const photos = data.photos;
  // The viewer works on any indexed source; here it is just the result list.
  const source: LoadedSource = {
    count: photos.length,
    buckets: [],
    version: 0,
    get: (i) => photos[i],
    load: () => Promise.resolve(),
    range: (a, b) => Promise.resolve(photos.slice(a, b + 1)),
    update: () => void refetch(),
  };
  return (
    <>
      <PageHeader title={`“${q}”`} />
      <Shelf title="Movies and shows" width={136}>
        {data.titles.map((t) => (
          <PosterCard key={t.id} item={t} />
        ))}
      </Shelf>
      <Shelf title="Artists" width={124}>
        {data.artists.map((a) => (
          <ArtistCard key={a.id} item={a} />
        ))}
      </Shelf>
      <Shelf title="Albums" width={136}>
        {data.albums.map((a) => (
          <AlbumCard key={a.id} item={a} />
        ))}
      </Shelf>
      <Shelf title="Photos" width={136}>
        {photos.map((p, i) => (
          <button key={p.id} type="button" aria-label="Open photo" onClick={() => setOpen(i)} className="block w-full">
            <Picture src={thumb(p.id, "sm", p.r)} icon={Image} className="aspect-square rounded-md" />
          </button>
        ))}
      </Shelf>
      {data.tracks.length > 0 && (
        <section>
          <SectionTitle title="Tracks" />
          <TrackList tracks={data.tracks} />
        </section>
      )}
      {open !== null && photos[open] && (
        <Lightbox
          source={source}
          index={open}
          onIndex={setOpen}
          onClose={() => setOpen(null)}
          onPlay={() => startSlideshow(photos.map((p) => [p.id, p.v, p.r]))}
        />
      )}
    </>
  );
}
