import { expect, test } from "vitest";
import { nearest, type Box } from "./geometry";

const box = (left: number, top: number, w = 100, h = 100): Box => ({ left, top, right: left + w, bottom: top + h });

test("moves inside a grid", () => {
  const grid = [0, 1, 2, 3, 4, 5].map((i) => box((i % 3) * 120, Math.floor(i / 3) * 120));
  expect(nearest(grid[1], grid, "right")).toBe(2);
  expect(nearest(grid[1], grid, "left")).toBe(0);
  expect(nearest(grid[1], grid, "down")).toBe(4);
  expect(nearest(grid[4], grid, "up")).toBe(1);
  expect(nearest(grid[2], grid, "right")).toBe(-1);
});

test("an incomplete last row is reached from any column", () => {
  const grid = [box(0, 0), box(120, 0), box(240, 0), box(0, 120)];
  expect(nearest(grid[2], grid, "down")).toBe(3);
});

test("the next row wins over a better aligned one further away", () => {
  const all = [box(600, 0), box(0, 120), box(600, 900)];
  expect(nearest(all[0], all, "down")).toBe(1);
});

test("left and right don't change line", () => {
  const all = [box(0, 0), box(200, 300)];
  expect(nearest(all[0], all, "right")).toBe(-1);
});

test("a focused element that grew still sees its neighbours", () => {
  const grown = { left: -5, top: -5, right: 105, bottom: 105 };
  expect(nearest(grown, [grown, box(100, 0)], "right")).toBe(1);
});
