import { expect, test } from "vitest";
import { bounds, viewArea } from "./map";

const box = (s: number, w: number, n: number, e: number) => ({ getSouth: () => s, getWest: () => w, getNorth: () => n, getEast: () => e });

test("the visible area keeps to real coordinates", () => {
  expect(viewArea(box(40, -4, 41, -3))).toBe("40.00000,-4.00000,41.00000,-3.00000");
  // Wider than the world, and taller than the poles.
  expect(viewArea(box(-95, -300, 95, 300))).toBe("-90.00000,-180.00000,90.00000,180.00000");
  // Across the date line the west is greater than the east.
  expect(viewArea(box(-20, 170, -10, 190))).toBe("-20.00000,170.00000,-10.00000,-170.00000");
  expect(viewArea(box(-20, -190, -10, -170))).toBe("-20.00000,170.00000,-10.00000,-170.00000");
});

test("an area gives the corners of the map", () => {
  expect(bounds("40.5,-4,41,-3")).toEqual([
    [40.5, -4],
    [41, -3],
  ]);
});
