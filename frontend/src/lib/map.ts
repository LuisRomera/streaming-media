interface Box {
  getSouth(): number;
  getWest(): number;
  getNorth(): number;
  getEast(): number;
}

const lat = (v: number) => Math.min(90, Math.max(-90, v));
/** Longitude between -180 and 180. */
export const wrap = (v: number) => (v >= -180 && v <= 180 ? v : ((((v + 180) % 360) + 360) % 360) - 180);

/** What a map shows, as the server takes it: south, west, north, east. */
export function viewArea(b: Box): string {
  const [w, e] = [b.getWest(), b.getEast()];
  const all = e - w >= 360;
  return [lat(b.getSouth()), all ? -180 : wrap(w), lat(b.getNorth()), all ? 180 : wrap(e)].map((v) => v.toFixed(5)).join(",");
}

/** The two corners of an area. */
export function bounds(area: string): [[number, number], [number, number]] {
  const [s, w, n, e] = area.split(",").map(Number);
  return [
    [s, w],
    [n, e],
  ];
}
