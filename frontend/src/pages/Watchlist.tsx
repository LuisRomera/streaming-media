import { useQuery } from "@tanstack/react-query";
import { Bookmark } from "lucide-react";
import { POSTER_HEIGHT, PosterCard } from "../components/cards";
import { VirtualGrid } from "../components/scroll";
import { Empty, Failure, PageHeader, Spinner } from "../components/ui";
import { api } from "../lib/api";
import type { Card } from "../lib/types";

export function Watchlist() {
  const { data, error, refetch } = useQuery({ queryKey: ["titles", "watchlist"], queryFn: () => api.get<Card[]>("/watchlist") });
  return (
    <>
      <PageHeader title="My list" />
      {error ? (
        <Failure error={error} retry={() => void refetch()} />
      ) : !data ? (
        <Spinner />
      ) : data.length === 0 ? (
        <Empty icon={Bookmark} title="Your list is empty">
          Save movies and shows for later with the bookmark on their page.
        </Empty>
      ) : (
        <VirtualGrid items={data} minWidth={130} gap={16} height={POSTER_HEIGHT} itemKey={(i) => i.id} render={(i) => <PosterCard item={i} />} />
      )}
    </>
  );
}
