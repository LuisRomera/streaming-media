export function bytes(n: number): string {
  const units = ["B", "KB", "MB", "GB", "TB"];
  let i = 0;
  while (n >= 1000 && i < units.length - 1) {
    n /= 1024;
    i++;
  }
  return `${i > 0 && n < 10 ? n.toFixed(1) : Math.round(n)} ${units[i]}`;
}

/** 3725 -> "1:02:05" */
export function clock(seconds: number): string {
  if (!Number.isFinite(seconds) || seconds < 0) seconds = 0;
  const s = Math.floor(seconds);
  const pad = (x: number) => String(x).padStart(2, "0");
  const h = Math.floor(s / 3600);
  const m = Math.floor(s / 60) % 60;
  return h ? `${h}:${pad(m)}:${pad(s % 60)}` : `${m}:${pad(s % 60)}`;
}

/** 5520 s -> "1 h 32 min" */
export function runtime(seconds: number): string {
  const min = Math.round(seconds / 60);
  if (min < 60) return `${Math.max(min, 1)} min`;
  return min % 60 ? `${Math.floor(min / 60)} h ${min % 60} min` : `${min / 60} h`;
}

export const count = (n: number, one: string, many = `${one}s`) => `${n.toLocaleString()} ${n === 1 ? one : many}`;

/** Capture dates carry no time zone, so they are parsed and shown as local time. */
export function localDate(iso: string): Date {
  return new Date(iso.length === 10 ? `${iso}T00:00:00` : iso);
}

/** Today for the person, not for the server, as 2026-12-25. */
export function today(now = new Date()): string {
  const pad = (n: number) => String(n).padStart(2, "0");
  return `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}`;
}

const dayThisYear = new Intl.DateTimeFormat(undefined, { weekday: "short", day: "numeric", month: "long" });
const dayFull = new Intl.DateTimeFormat(undefined, { weekday: "short", day: "numeric", month: "long", year: "numeric" });
const month = new Intl.DateTimeFormat(undefined, { month: "long", year: "numeric" });
const dateTime = new Intl.DateTimeFormat(undefined, { dateStyle: "long", timeStyle: "short" });
const short = new Intl.DateTimeFormat(undefined, { dateStyle: "medium" });
const shortTime = new Intl.DateTimeFormat(undefined, { dateStyle: "medium", timeStyle: "short" });

/** Day the server gives to photos whose date is meaningless; it sorts after all others. */
const UNDATED = "0001";
export const isUndated = (day: string) => day.startsWith(UNDATED);

export function dayLabel(iso: string): string {
  if (isUndated(iso)) return "No date";
  const d = localDate(iso);
  const today = new Date();
  const diff = Math.round((new Date(today.toDateString()).getTime() - d.getTime()) / 86_400_000);
  if (diff === 0) return "Today";
  if (diff === 1) return "Yesterday";
  return (d.getFullYear() === today.getFullYear() ? dayThisYear : dayFull).format(d);
}
export const monthLabel = (iso: string) => (isUndated(iso) ? "No date" : month.format(localDate(iso)));
export const yearLabel = (iso: string) => (isUndated(iso) ? "No date" : iso.slice(0, 4));
export const dateTimeLabel = (iso: string) => dateTime.format(localDate(iso));
export const shortDate = (v: string | number) => short.format(typeof v === "string" ? localDate(v) : v);
export const shortDateTime = (v: string | number) => shortTime.format(typeof v === "string" ? new Date(v) : v);

export const episodeCode = (season: number, number: number) =>
  season === 0 ? `Special ${number}` : `S${String(season).padStart(2, "0")}E${String(number).padStart(2, "0")}`;

export function language(code: string | null | undefined): string | null {
  if (!code) return null;
  try {
    const name = new Intl.DisplayNames(undefined, { type: "language" }).of(code) ?? code;
    return name[0].toLocaleUpperCase() + name.slice(1);
  } catch {
    return code;
  }
}

/** Folder above `path`, or null when it is one of the library folders (or there is none). */
export function parentFolder(path: string | null, roots: { path: string }[] | undefined): string | null {
  if (!path || roots?.some((r) => r.path === path)) return null;
  return path.replace(/\/[^/]+$/, "") || null;
}
