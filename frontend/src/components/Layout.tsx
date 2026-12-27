import { FolderOpen, LibraryBig, LogOut, Menu as MenuIcon, Search, Settings, Trash2, Upload, X } from "lucide-react";
import { Suspense, useEffect, useRef, useState } from "react";
import { Link, NavLink, Outlet, useLocation, useNavigate, useNavigationType, useSearchParams } from "react-router";
import { api, queryClient } from "../lib/api";
import { useLive } from "../lib/events";
import { useAmbient } from "../lib/ambient";
import { currentTrack, music, useMusic } from "../lib/music";
import type { LibraryKind } from "../lib/types";
import { Activity } from "./Activity";
import { MusicBar } from "./MusicBar";
import { useSections, type Section } from "./nav";
import { ScrollContext } from "./scroll";
import { cx, Menu, Spinner } from "./ui";
import { openUpload, UploadHost } from "./UploadDialog";

const MANAGE: Section[] = [
  { to: "/files", label: "Files", icon: FolderOpen },
  { to: "/libraries", label: "Libraries", icon: LibraryBig },
  { to: "/trash", label: "Trash", icon: Trash2 },
  { to: "/settings", label: "Settings", icon: Settings },
];

/** Ring with the progress of the running scans; it links to the libraries. */
function ScanStatus({ wide }: { wide?: boolean }) {
  const jobs = Object.values(useLive((s) => s.jobs));
  const enrich = useLive((s) => s.enrich);
  if (!jobs.length && !enrich) return null;
  const done = jobs.reduce((n, j) => n + j.done, 0);
  const total = jobs.reduce((n, j) => n + j.total, 0);
  const part = total ? done / total : 0;
  const text = jobs.length
    ? `Updating library${total ? `, ${Math.floor(part * 100)}%` : ""}`
    : `Fetching music details, ${enrich?.remaining} left`;
  const short = jobs.length ? text : `Music details, ${enrich?.remaining} left`;
  return (
    <Link to="/libraries" aria-label={text} title={text} className={cx(
        "flex h-9 shrink-0 items-center rounded-lg hover:bg-ink/10",
        wide ? "gap-3 px-3 text-[13px] text-soft hover:text-ink" : "w-9 justify-center",
      )}
    >
      <svg viewBox="0 0 24 24" className={cx("size-4.5 shrink-0 -rotate-90", !total && "animate-spin")}>
        <circle cx="12" cy="12" r="9" fill="none" strokeWidth="3.5" className="stroke-ink/20" />
        <circle
          cx="12"
          cy="12"
          r="9"
          fill="none"
          strokeWidth="3.5"
          strokeLinecap="round"
          pathLength={100}
          strokeDasharray={`${total ? Math.max(3, part * 100) : 25} 100`}
          className="stroke-accent"
        />
      </svg>
      {wide && <span className="truncate tabular-nums">{short}</span>}
    </Link>
  );
}

function SearchBox() {
  const navigate = useNavigate();
  const { pathname } = useLocation();
  const [params] = useSearchParams();
  const active = pathname === "/search";
  const query = active ? (params.get("q") ?? "") : "";
  const [text, setText] = useState(query);
  const typed = useRef(false);
  useEffect(() => {
    if (!typed.current) setText(query);
  }, [query]);
  useEffect(() => {
    if (!typed.current) return;
    const t = setTimeout(() => {
      typed.current = false;
      if (text.trim()) void navigate(`/search?q=${encodeURIComponent(text.trim())}`, { replace: active });
    }, 250);
    return () => clearTimeout(t);
  }, [text, navigate, active]);
  return (
    <div className="relative min-w-0 flex-1">
      <Search className="pointer-events-none absolute top-2.5 left-3 size-4 text-faint" />
      <input
        type="search"
        aria-label="Search everything"
        placeholder="Search"
        value={text}
        onChange={(e) => {
          typed.current = true;
          setText(e.target.value);
        }}
        className="h-9 w-full rounded-full bg-ink/8 pr-9 pl-9.5 text-sm outline-none transition-colors placeholder:text-faint hover:bg-ink/12 focus:bg-ink/12 focus:ring-1 focus:ring-accent lg:rounded-xl lg:text-[13px] [&::-webkit-search-cancel-button]:hidden"
      />
      {text && (
        <button
          type="button"
          aria-label="Clear search"
          onClick={(e) => {
            typed.current = false;
            setText("");
            e.currentTarget.parentElement?.querySelector("input")?.focus();
          }}
          className="absolute top-1.5 right-1.5 flex size-6 items-center justify-center rounded-full text-faint hover:bg-ink/10 hover:text-ink"
        >
          <X size={14} />
        </button>
      )}
    </div>
  );
}

const positions = new Map<string, number>();

/** Restores the scroll position when going back, and starts at the top otherwise. */
function useScrollRestoration(ref: React.RefObject<HTMLElement | null>) {
  const { key, pathname } = useLocation();
  const type = useNavigationType();
  const previous = useRef(pathname);
  useEffect(() => {
    const el = ref.current;
    if (!el) return;
    const changed = previous.current !== pathname;
    previous.current = pathname;
    if (changed) {
      const target = type === "POP" ? (positions.get(key) ?? 0) : 0;
      // The page may still be growing while its data loads.
      let tries = 0;
      const apply = () => {
        el.scrollTop = target;
        if (Math.abs(el.scrollTop - target) > 2 && tries++ < 30) frame = requestAnimationFrame(apply);
      };
      let frame = requestAnimationFrame(apply);
      const save = () => positions.set(key, el.scrollTop);
      el.addEventListener("scroll", save, { passive: true });
      return () => {
        cancelAnimationFrame(frame);
        el.removeEventListener("scroll", save);
      };
    }
    const save = () => positions.set(key, el.scrollTop);
    el.addEventListener("scroll", save, { passive: true });
    return () => el.removeEventListener("scroll", save);
  }, [key, pathname, type, ref]);
}

/** Soft light behind the page, with the colours of the title or the album in it. */
function Ambient() {
  const image = useAmbient((s) => s.image);
  const [layers, setLayers] = useState<string[]>([]);
  useEffect(() => {
    // The previous one stays below while the new one appears.
    if (image) setLayers((l) => [...l.filter((x) => x !== image).slice(-1), image]);
  }, [image]);
  return (
    <div
      aria-hidden
      className={cx("pointer-events-none absolute inset-0 -z-10 overflow-hidden transition-opacity duration-700", image ? "opacity-40" : "opacity-0")}
    >
      {layers.map((src) => (
        <img key={src} src={src} alt="" className="ambient fade-in" />
      ))}
      <div className="absolute inset-0 bg-linear-to-b from-transparent via-bg/40 to-bg/90" />
    </div>
  );
}

const ROW = "flex h-9.5 w-full shrink-0 items-center gap-3 rounded-xl px-3 text-left text-[13.5px] transition-colors";
const CURRENT = "bg-ink/12 font-medium text-ink [&_svg]:text-accent";

function SideLink({ to, label, icon: Icon, end, pages }: Section) {
  const { pathname } = useLocation();
  const open = !!pages && (pathname === to || pathname.startsWith(`${to}/`));
  return (
    <>
      <NavLink
        to={to}
        end={end}
        className={({ isActive }) =>
          cx(
            ROW,
            // With its pages in sight, the current one of them is marked instead.
            open ? "font-medium text-ink" : isActive ? CURRENT : "text-soft hover:bg-ink/6 hover:text-ink",
          )
        }
      >
        <Icon size={18} strokeWidth={1.8} className="shrink-0" />
        <span className="truncate">{label}</span>
      </NavLink>
      {open && (
        <div role="group" aria-label={label} className="mb-1.5 ml-5 flex flex-col gap-0.5 border-l border-ink/10 pl-2.5">
          {pages.map((p) => (
            <NavLink
              key={p.to}
              to={p.to}
              end={p.end}
              className={({ isActive }) =>
                cx(
                  "flex h-8 shrink-0 items-center gap-2.5 rounded-lg px-2.5 text-[13px] transition-colors",
                  isActive ? CURRENT : "text-soft hover:bg-ink/6 hover:text-ink",
                )
              }
            >
              <p.icon size={15} strokeWidth={1.8} className="shrink-0" />
              {p.label}
            </NavLink>
          ))}
        </div>
      )}
    </>
  );
}

/** What is most likely to be uploaded from a page. */
const kindOf = (pathname: string): LibraryKind =>
  (["movies", "shows", "documentaries", "photos", "music"] as const).find((k) => pathname.startsWith(`/${k}`)) ?? "photos";

/** Menu at the left of wide screens. */
function SideMenu({ sections, onSignOut }: { sections: Section[]; onSignOut?: () => void }) {
  const { pathname } = useLocation();
  return (
    <aside className="glass absolute inset-y-3 left-3 z-20 hidden w-[calc(var(--side)-0.75rem)] flex-col rounded-3xl lg:flex">
      <div className="px-3 pt-5 pb-3">
        <Link to="/" aria-label="Home" className="mb-4 flex w-fit items-center gap-2.5 rounded-lg px-2">
          <img src="/icon.svg" alt="" className="size-7" />
          <span className="display text-base whitespace-nowrap">Streaming Media</span>
        </Link>
        <div className="flex">
          <SearchBox />
        </div>
      </div>
      <nav aria-label="Main" className="flex min-h-0 flex-1 flex-col gap-0.5 overflow-y-auto px-3 pb-3 [scrollbar-width:thin]">
        {sections.map((s) => (
          <SideLink key={s.to} {...s} />
        ))}
        <div className="mx-3 my-2.5 h-px shrink-0 bg-ink/8" />
        <button type="button" onClick={() => openUpload(kindOf(pathname))} className={cx(ROW, "text-soft hover:bg-ink/6 hover:text-ink")}>
          <Upload size={18} strokeWidth={1.8} className="shrink-0" />
          Upload
        </button>
        {MANAGE.map((s) => (
          <SideLink key={s.to} {...s} />
        ))}
        <div className="mt-auto flex shrink-0 flex-col gap-0.5 pt-4">
          <ScanStatus wide />
          {onSignOut && (
            <button type="button" onClick={onSignOut} className={cx(ROW, "text-faint hover:bg-ink/6 hover:text-ink")}>
              <LogOut size={18} strokeWidth={1.8} className="shrink-0" />
              Sign out
            </button>
          )}
        </div>
      </nav>
    </aside>
  );
}

export function Layout({ authEnabled }: { authEnabled: boolean }) {
  const scroll = useRef<HTMLDivElement>(null);
  const [scrolled, setScrolled] = useState(false);
  const navigate = useNavigate();
  const sections = useSections();
  const { pathname } = useLocation();
  // Pages of the same section change in place.
  const section = pathname.startsWith("/music") ? "/music" : pathname;
  const playing = useMusic((s) => !!currentTrack(s));
  useScrollRestoration(scroll);
  const signOut = async () => {
    music.clear();
    await api.post("/auth/logout").catch(() => undefined);
    queryClient.clear();
    window.location.assign("/");
  };
  // The bar at the bottom of phones has room for five; the rest is in the menu.
  const extra = (s: Section) => s.to === "/documentaries" || s.to === "/watchlist";
  const main = sections.filter((s) => !extra(s));
  const more = [...sections.filter(extra), ...MANAGE];
  const menu = [
    { label: "Upload", icon: Upload, onSelect: () => openUpload(kindOf(pathname)) },
    ...more.map(({ to, label, icon }) => ({ label, icon, onSelect: () => void navigate(to) })),
    authEnabled && { label: "Sign out", icon: LogOut, separate: true, onSelect: () => void signOut() },
  ];
  return (
    <div className="relative isolate h-full overflow-hidden">
      <Ambient />
      <SideMenu sections={sections} onSignOut={authEnabled ? () => void signOut() : undefined} />
      <div ref={scroll} onScroll={(e) => setScrolled(e.currentTarget.scrollTop > 24)} className="relative h-full overflow-x-hidden overflow-y-auto">
          <header
            className={cx(
              "sticky top-0 z-30 -mb-(--header) flex h-(--header) items-center gap-2 px-(--gutter) transition-colors duration-300 lg:hidden",
              scrolled ? "bg-bg/80 backdrop-blur-xl" : "bg-linear-to-b from-bg/70 to-transparent",
            )}
          >
            <Link to="/" aria-label="Home" className="mr-1 shrink-0 rounded-lg">
              <img src="/icon.svg" alt="" className="size-8" />
            </Link>
            <SearchBox />
            <ScanStatus />
            <Menu icon={MenuIcon} label="Menu" items={menu} />
          </header>
          <main className={cx("relative min-h-full px-(--gutter) pt-[calc(var(--header)+1rem)] lg:pt-8 lg:pl-[calc(var(--side)+var(--gutter))]", playing ? "pb-48 lg:pb-32" : "pb-28 lg:pb-12")}>
            <ScrollContext value={scroll}>
              <Suspense fallback={<Spinner />}>
                <div key={section} className="page-in">
                  <Outlet />
                </div>
              </Suspense>
            </ScrollContext>
          </main>
      </div>
      <Activity />
      <UploadHost />
      {/* They float over the page, which leaves room for them at its end. */}
      <div className="pointer-events-none absolute inset-x-0 bottom-0 z-30 flex flex-col gap-2 p-2 pb-[calc(0.5rem+env(safe-area-inset-bottom))] *:pointer-events-auto lg:left-(--side) lg:px-(--gutter) lg:pb-4">
      <MusicBar />
      <nav aria-label="Sections" className="glass flex shrink-0 rounded-[1.75rem] px-1 lg:hidden">
        {main.map(({ to, label, icon: Icon, end }) => (
          <NavLink
            key={to}
            to={to}
            end={end}
            className={({ isActive }) =>
              cx("flex flex-1 flex-col items-center gap-0.5 pt-2 pb-2 text-[11px] transition-colors", isActive ? "font-medium text-ink" : "text-soft")
            }
          >
            {({ isActive }) => (
              <>
                <span className={cx("rounded-full px-4 py-0.5 transition-colors", isActive && "bg-ink/14 text-accent")}>
                  <Icon size={20} strokeWidth={1.8} />
                </span>
                {label}
              </>
            )}
          </NavLink>
        ))}
      </nav>
      </div>
    </div>
  );
}
