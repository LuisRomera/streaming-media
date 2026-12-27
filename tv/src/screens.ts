import { createSignal } from "solid-js";
import type { PhotoSource } from "./photos";
import type { Category } from "../../frontend/src/lib/types";

/** What each screen needs to be opened. */
export type Screen =
  | { page: "home" }
  | { page: "titles"; category: Category }
  | { page: "title"; id: number }
  | { page: "watch"; file: number; start?: number }
  | { page: "music" }
  | { page: "albums" }
  | { page: "artists" }
  | { page: "album"; id: number }
  | { page: "artist"; id: number }
  | { page: "playlist"; id: number }
  | { page: "mix"; id: string }
  | { page: "songs" }
  | { page: "playing" }
  | { page: "radio" }
  | { page: "photos" }
  | { page: "photo-albums" }
  | { page: "photo-list"; title: string; filter: Record<string, string | number | boolean> }
  | { page: "viewer"; photos: PhotoSource; index: number }
  | { page: "search" }
  | { page: "settings" };
export type Section = Extract<Screen["page"], "home" | "music" | "radio" | "photos" | "search" | "settings"> | Category;

/** The ones below stay as they were, so going back is immediate and keeps the place. */
export const [stack, setStack] = createSignal<Screen[]>([{ page: "home" }]);
export const top = () => stack()[stack().length - 1];
/** These take the whole screen. */
export const isFull = (s: Screen) => s.page === "watch" || s.page === "playing" || s.page === "viewer";

export const open = (s: Screen) => setStack((all) => [...all, s]);
/** Instead of the one that is open: the next episode. */
export const replace = (s: Screen) => setStack((all) => [...all.slice(0, -1), s]);
export const start = (s: Screen) => setStack([s]);
export const back = () => setStack((all) => (all.length > 1 ? all.slice(0, -1) : all));

export const sectionOf = (s: Screen): Section => {
  switch (s.page) {
    case "titles":
      return s.category;
    case "home":
    case "music":
    case "radio":
    case "photos":
    case "search":
    case "settings":
      return s.page;
    default:
      return "home";
  }
};
