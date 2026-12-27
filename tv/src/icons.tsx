import type { JSX } from "solid-js";

/** Outlines on a grid of 24, in the style of the web application. */
const PATHS = {
  home: "M3 11l9-8 9 8v9a1 1 0 0 1-1 1h-5v-6H9v6H4a1 1 0 0 1-1-1z",
  movies: "M4 4h16v16H4zM8 4v16M16 4v16M4 9h4M4 15h4M16 9h4M16 15h4",
  shows: "M3 7h18v13H3zM8 3l4 4 4-4",
  documentaries: "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM3 12h18M12 3c3 3 3 15 0 18M12 3c-3 3-3 15 0 18",
  music: "M9 18V5l12-2v13M9 18a3 3 0 1 1-6 0 3 3 0 0 1 6 0zM21 16a3 3 0 1 1-6 0 3 3 0 0 1 6 0z",
  radio: "M5 9h14a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-8a2 2 0 0 1 2-2zM6 9l11-6M8 17a2 2 0 1 0 0-4 2 2 0 0 0 0 4zM14 14h4M14 17h4",
  photos: "M4 4h16v16H4zM4 16l5-5 4 4 3-3 4 4M15 9h.01",
  search: "M11 18a7 7 0 1 0 0-14 7 7 0 0 0 0 14zM20 20l-4-4",
  settings: "M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6zM12 2v3M12 19v3M2 12h3M19 12h3M5 5l2 2M17 17l2 2M19 5l-2 2M7 17l-2 2",
  play: "M7 4l13 8-13 8z",
  pause: "M7 4h3v16H7zM14 4h3v16h-3z",
  next: "M5 4l10 8-10 8zM19 5v14",
  previous: "M19 4L9 12l10 8zM5 5v14",
  restart: "M4 4v6h6M4.5 10a8 8 0 1 1-.5 4",
  check: "M4 12l6 6L20 6",
  list: "M6 3h12v18l-6-5-6 5z",
  star: "M12 3l2.8 5.8 6.2.9-4.500 4.400 1.100 6.300L12 17.400 6.400 20.400l1.100-6.300L3 9.700l6.200-.9z",
  subtitles: "M3 5h18v14H3zM7 14h3M13 14h4M7 10h6M16 10h1",
  audio: "M4 10v4M8 6v12M12 3v18M16 7v10M20 10v4",
  quality: "M4 21v-7M4 10V3M12 21v-9M12 8V3M20 21v-5M20 12V3M1 14h6M9 8h6M17 16h6",
  heart: "M12 20s-8-5-8-11a4.500 4.500 0 0 1 8-2.500A4.500 4.500 0 0 1 20 9c0 6-8 11-8 11z",
  shuffle: "M3 6h4l10 12h4M3 18h4l3-3.500M14 9.500L17 6h4M18 3l3 3-3 3M18 15l3 3-3 3",
  repeat: "M17 2l4 4-4 4M3 11V9a3 3 0 0 1 3-3h15M7 22l-4-4 4-4M21 13v2a3 3 0 0 1-3 3H3",
  person: "M12 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM4 21a8 8 0 0 1 16 0",
  album: "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM12 14a2 2 0 1 0 0-4 2 2 0 0 0 0 4z",
} as const;
export type IconName = keyof typeof PATHS;
const SOLID = new Set<IconName>(["play", "pause", "next", "previous", "star"]);

export const Icon = (p: { name: IconName; filled?: boolean; class?: string }): JSX.Element => (
  <svg
    class={`icon ${p.class ?? ""}`}
    viewBox="0 0 24 24"
    fill={p.filled || SOLID.has(p.name) ? "currentColor" : "none"}
    stroke="currentColor"
    stroke-width="1.8"
    stroke-linecap="round"
    stroke-linejoin="round"
    aria-hidden="true"
  >
    <path d={PATHS[p.name]} />
  </svg>
);
