import { describe, expect, it } from "vitest";
import { buildChunks, buildRows, findByStart, groupBuckets, rowAt, type Bucket } from "./timeline";

const buckets: Bucket[] = [
  ["2024-05-03", 3],
  ["2024-05-01", 950],
  ["2024-04-30", 10],
  ["2023-12-31", 395],
];

describe("timeline", () => {
  it("covers every item exactly once", () => {
    const chunks = buildChunks(buckets);
    let next = 0;
    for (const c of chunks) {
      expect(c.start).toBe(next);
      expect(c.limit).toBeLessThanOrEqual(400);
      next += c.limit;
    }
    expect(next).toBe(1358);
    // Newest first: `from` is the older end of the range.
    expect(chunks.every((c) => c.from <= c.to)).toBe(true);
    expect(chunks.filter((c) => c.from === "2024-05-01").map((c) => c.offset)).toEqual([0, 400, 800]);
    expect(chunks[findByStart(chunks, 5)].from).toBe("2024-05-01");
    expect(chunks[findByStart(chunks, 1357)].to).toBe("2023-12-31");
  });

  it("merges quiet days into one request", () => {
    const quiet: Bucket[] = Array.from({ length: 28 }, (_, i) => [`2024-02-${String(28 - i).padStart(2, "0")}`, 2]);
    expect(buildChunks(quiet)).toEqual([{ from: "2024-02-01", to: "2024-02-28", offset: 0, limit: 56, start: 0 }]);
  });

  it("groups by month and year without touching the source", () => {
    expect(groupBuckets(buckets, "month")).toEqual([
      ["2024-05-03", 953],
      ["2024-04-30", 10],
      ["2023-12-31", 395],
    ]);
    expect(groupBuckets(buckets, "year").map((g) => g[1])).toEqual([963, 395]);
    expect(buckets[0][1]).toBe(3);
  });

  it("lays out rows and finds them by offset", () => {
    const rows = buildRows(groupBuckets(buckets, "day"), 4, 100, 4, 40);
    expect(rows[0]).toMatchObject({ kind: "header", top: 0 });
    expect(rows[1]).toMatchObject({ kind: "items", start: 0, count: 3, top: 40 });
    expect(rows[2]).toMatchObject({ kind: "header", start: 3, top: 144 });
    expect(rowAt(rows, 143)).toBe(1);
    expect(rowAt(rows, 144)).toBe(2);
    const last = rows[rows.length - 1];
    expect(last.start + last.count).toBe(1358);
  });

  it("keeps undated photos in their own group at the end", () => {
    const list: Bucket[] = [...buckets, ["0001-01-01", 2]];
    for (const g of ["day", "month", "year"] as const) expect(groupBuckets(list, g).at(-1)).toEqual(["0001-01-01", 2]);
    expect(buildChunks(list).at(-1)).toMatchObject({ from: "0001-01-01", to: "2023-12-31", limit: 397 });
  });

  it("handles an empty library", () => {
    expect(buildChunks([])).toEqual([]);
    expect(buildRows([], 4, 100, 4, 40)).toEqual([]);
  });
});
