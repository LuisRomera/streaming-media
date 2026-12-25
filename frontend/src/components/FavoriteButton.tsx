import { useQuery } from "@tanstack/react-query";
import { Heart } from "lucide-react";
import { api, queryClient } from "../lib/api";
import type { Track } from "../lib/types";
import { attempt } from "../lib/ui";
import { cx, IconButton } from "./ui";

const KEY = ["favorites"];

/** Songs with a heart, which are also a playlist. */
export function useFavorites() {
  const { data } = useQuery({ queryKey: KEY, queryFn: () => api.get<number[]>("/music/favorites"), staleTime: 60_000, select: (ids) => new Set(ids) });
  return data;
}

export async function setFavorite(tracks: number[], favorite: boolean) {
  await queryClient.cancelQueries({ queryKey: KEY });
  const before = queryClient.getQueryData<number[]>(KEY);
  const rest = (before ?? []).filter((id) => !tracks.includes(id));
  queryClient.setQueryData(KEY, favorite ? [...rest, ...tracks] : rest);
  const ok = await attempt(
    () => api.post("/music/favorites", { tracks, favorite }),
    favorite ? "Added to Favorites" : "Removed from Favorites",
  );
  if (!ok) queryClient.setQueryData(KEY, before);
  void queryClient.invalidateQueries({ predicate: (q) => ["favorites", "playlists", "playlist"].includes(String(q.queryKey[0])) });
}

/** Heart of a song. Radio stations aren't files, so they don't have one. */
export function FavoriteButton({ track, className, size }: { track: Track; className?: string; size?: number }) {
  const on = useFavorites()?.has(track.id) ?? false;
  if (track.stream) return null;
  return (
    <IconButton
      icon={Heart}
      label={on ? "Remove from Favorites" : "Add to Favorites"}
      aria-pressed={on}
      active={on}
      filled={on}
      size={size}
      onClick={() => void setFavorite([track.id], !on)}
      className={cx("transition active:scale-75", className)}
    />
  );
}
