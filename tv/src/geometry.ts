/** Which element the remote goes to. Only maths, so that it can be tested without a screen. */
export type Direction = "up" | "down" | "left" | "right";
export interface Box {
  left: number;
  top: number;
  right: number;
  bottom: number;
}

/** Distance between two ranges, 0 when they share a part. */
const apart = (a1: number, a2: number, b1: number, b2: number) => Math.max(0, b1 - a2, a1 - b2);
/** Focused elements grow a little and may overlap their neighbours. */
const SLACK = 8;

/** Position in `boxes` of the best one from `from`, or -1. */
export function nearest(from: Box, boxes: Box[], dir: Direction): number {
  const vertical = dir === "up" || dir === "down";
  let best = -1;
  let score = Infinity;
  boxes.forEach((b, i) => {
    const ahead =
      dir === "down" ? b.top - from.bottom : dir === "up" ? from.top - b.bottom : dir === "right" ? b.left - from.right : from.left - b.right;
    if (ahead < -SLACK) return;
    const aside = vertical ? apart(from.left, from.right, b.left, b.right) : apart(from.top, from.bottom, b.top, b.bottom);
    // Left and right stay in their line.
    if (!vertical && aside > 0) return;
    const centre = vertical ? Math.abs(b.left + b.right - from.left - from.right) : Math.abs(b.top + b.bottom - from.top - from.bottom);
    const s = Math.max(ahead, 0) + aside * 0.4 + centre * 0.01;
    if (s < score) {
      score = s;
      best = i;
    }
  });
  return best;
}
