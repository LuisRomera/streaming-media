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

export async function setFavorite(tracks: number[], favorite: boolean, quiet = false) {
  await queryClient.cancelQueries({ queryKey: KEY });
  const before = new Set(queryClient.getQueryData<number[]>(KEY));
  // Only these: meanwhile other songs may get their heart.
  const changed = tracks.filter((id) => before.has(id) !== favorite);
  const mark = (on: boolean) =>
    queryClient.setQueryData<number[]>(KEY, (ids = []) => [...ids.filter((id) => !changed.includes(id)), ...(on ? changed : [])]);
  mark(favorite);
  const ok = await attempt(
    () => api.post("/music/favorites", { tracks, favorite }),
    quiet ? undefined : favorite ? "Added to Favorites" : "Removed from Favorites",
  );
  if (!ok) mark(!favorite);
  void queryClient.invalidateQueries({ predicate: (q) => ["favorites", "playlists", "playlist"].includes(String(q.queryKey[0])) });
}

interface Props {
  track: Track;
  className?: string;
  size?: number;
  /** Without a message for each one when several are added. */
  quiet?: boolean;
}

/** Heart of a song. Radio stations aren't files, so they don't have one. */
export function FavoriteButton({ track, className, size, quiet }: Props) {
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
      onClick={() => void setFavorite([track.id], !on, quiet)}
      className={cx("transition active:scale-75", className)}
    />
  );
}
