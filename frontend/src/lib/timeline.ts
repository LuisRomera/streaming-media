/** Pure layout maths of the photo timeline: everything follows from the per-day counts. */
export type Bucket = [day: string, count: number];
export type Grouping = "day" | "month" | "year";

export interface Chunk {
  from: string;
  to: string;
  offset: number;
  limit: number;
  /** Index of the first item in the whole timeline. */
  start: number;
}

export interface Row {
  kind: "header" | "items";
  /** First item index and number of items (of the group for headers, of the row otherwise). */
  start: number;
  count: number;
  day: string;
  top: number;
  height: number;
}

const CHUNK = 400;

/** Splits the timeline in requests of about `CHUNK` items; crowded days are paged. */
export function buildChunks(buckets: Bucket[]): Chunk[] {
  const chunks: Chunk[] = [];
  let index = 0;
  let open: Chunk | null = null;
  for (const [day, count] of buckets) {
    if (open && open.limit + count > CHUNK) {
      chunks.push(open);
      open = null;
    }
    if (count > CHUNK) {
      for (let offset = 0; offset < count; offset += CHUNK) {
        const limit = Math.min(CHUNK, count - offset);
        chunks.push({ from: day, to: day, offset, limit, start: index + offset });
      }
    } else if (open) {
      open.from = day;
      open.limit += count;
    } else {
      open = { from: day, to: day, offset: 0, limit: count, start: index };
    }
    index += count;
  }
  if (open) chunks.push(open);
  return chunks;
}

/** Position of the chunk (or row) containing item `index`, by binary search. */
export function findByStart(list: { start: number }[], index: number): number {
  let lo = 0;
  let hi = list.length - 1;
  while (lo < hi) {
    const mid = (lo + hi + 1) >> 1;
    if (list[mid].start <= index) lo = mid;
    else hi = mid - 1;
  }
  return lo;
}

export function groupBuckets(buckets: Bucket[], grouping: Grouping): Bucket[] {
  if (grouping === "day") return buckets;
  const len = grouping === "month" ? 7 : 4;
  const out: Bucket[] = [];
  for (const [day, count] of buckets) {
    const last = out[out.length - 1];
    if (last && last[0].slice(0, len) === day.slice(0, len)) last[1] += count;
    else out.push([day, count]);
  }
  return out;
}

export function buildRows(groups: Bucket[], columns: number, cell: number, gap: number, header: number): Row[] {
  const rows: Row[] = [];
  let index = 0;
  let top = 0;
  const push = (row: Omit<Row, "top">) => {
    rows.push({ ...row, top });
    top += row.height;
  };
  for (const [day, count] of groups) {
    push({ kind: "header", start: index, count, day, height: header });
    for (let i = 0; i < count; i += columns) {
      push({ kind: "items", start: index + i, count: Math.min(columns, count - i), day, height: cell + gap });
    }
    index += count;
  }
  return rows;
}

/** Row at a scroll offset. */
export function rowAt(rows: Row[], offset: number): number {
  let lo = 0;
  let hi = rows.length - 1;
  while (lo < hi) {
    const mid = (lo + hi + 1) >> 1;
    if (rows[mid].top <= offset) lo = mid;
    else hi = mid - 1;
  }
  return lo;
}
