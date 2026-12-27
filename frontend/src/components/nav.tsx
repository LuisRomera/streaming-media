import { useQuery } from "@tanstack/react-query";
import {
  Bookmark,
  BookOpen,
  CalendarOff,
  Clapperboard,
  Clock,
  CopyCheck,
  Disc3,
  FolderOpen,
  Guitar,
  Heart,
  Home,
  HelpCircle,
  LayoutGrid,
  Image,
  Images,
  ListMusic,
  MapPin,
  MicVocal,
  Music,
  Music2,
  Radio as RadioIcon,
  Sparkles,
  Tv,
  type LucideIcon,
} from "lucide-react";
import { useEffect, useRef } from "react";
import { NavLink, useLocation } from "react-router";
import { api } from "../lib/api";
import type { SystemInfo, UndatedPhotos } from "../lib/types";
import { cx, tab, tabsClass } from "./ui";

export interface Section {
  to: string;
  label: string;
  icon: LucideIcon;
  /** Pages inside the section; the first one is the section itself. */
  pages?: Section[];
  /** The address must be exactly this one to be the current page. */
  end?: boolean;
}

export const useUndated = (enabled = true) =>
  useQuery({ queryKey: ["photos", "undated"], queryFn: () => api.get<UndatedPhotos>("/photos/undated"), enabled });

const MUSIC: Section[] = [
  { to: "/music", label: "Albums", icon: Disc3, end: true },
  { to: "/music/for-you", label: "For you", icon: Sparkles },
  { to: "/music/artists", label: "Artists", icon: MicVocal },
  { to: "/music/tracks", label: "Tracks", icon: Music2 },
  { to: "/music/genres", label: "Genres", icon: Guitar },
  { to: "/music/playlists", label: "Playlists", icon: ListMusic },
  { to: "/music/radio", label: "Radio", icon: RadioIcon },
  { to: "/music/folders", label: "Folders", icon: FolderOpen },
];
const PHOTOS: Section[] = [
  { to: "/photos", label: "Timeline", icon: Clock, end: true },
  { to: "/photos/favorites", label: "Favorites", icon: Heart },
  { to: "/photos/albums", label: "Albums", icon: Images },
  { to: "/photos/map", label: "Map", icon: MapPin },
  { to: "/photos/folders", label: "Folders", icon: FolderOpen },
  { to: "/photos/duplicates", label: "Duplicates", icon: CopyCheck },
];

const videos = (to: "/movies" | "/shows" | "/documentaries"): Section[] => [
  { to, label: "All", icon: LayoutGrid, end: true },
  { to: `${to}/duplicates`, label: "Duplicates", icon: CopyCheck },
  { to: `${to}/unrecognized`, label: "Unrecognized", icon: HelpCircle },
];

/** Everything that can be browsed, in the order of the menu. */
export function useSections(): Section[] {
  const { pathname } = useLocation();
  const { data: system } = useQuery({ queryKey: ["system"], queryFn: () => api.get<SystemInfo>("/system") });
  const { data: undated } = useUndated(pathname.startsWith("/photos"));
  const photos = undated?.total ? [...PHOTOS, { to: "/photos/undated", label: "No date", icon: CalendarOff }] : PHOTOS;
  return [
    { to: "/", label: "Home", icon: Home, end: true },
    { to: "/movies", label: "Movies", icon: Clapperboard, pages: videos("/movies") },
    { to: "/shows", label: "TV shows", icon: Tv, pages: videos("/shows") },
    ...(system?.counts.documentaries ? [{ to: "/documentaries", label: "Documentaries", icon: BookOpen, pages: videos("/documentaries") }] : []),
    { to: "/watchlist", label: "My list", icon: Bookmark },
    { to: "/music", label: "Music", icon: Music, pages: MUSIC },
    { to: "/photos", label: "Photos", icon: Image, pages: photos },
  ];
}

/** Pages of a section as tabs, for the screens without the side menu. */
export function SectionTabs({ section }: { section: string }) {
  const pages = useSections().find((s) => s.to === section)?.pages ?? [];
  const { pathname } = useLocation();
  const row = useRef<HTMLElement>(null);
  useEffect(() => {
    const el = row.current;
    const current = el?.querySelector<HTMLElement>("[aria-current]");
    if (el && current) el.scrollLeft = current.offsetLeft - el.offsetLeft - (el.clientWidth - current.offsetWidth) / 2;
  }, [pathname, pages.length]);
  return (
    <nav ref={row} aria-label="Pages" className={cx(tabsClass, "mb-5 lg:hidden")}>
      {pages.map(({ to, label, end }) => (
        <NavLink key={to} to={to} end={end} className={({ isActive }) => tab(isActive)}>
          {label}
        </NavLink>
      ))}
    </nav>
  );
}
