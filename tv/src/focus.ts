import { nearest, type Direction } from "./geometry";

/**
 * Moves the focus with the arrows of the remote.
 * - `data-f`: can have the focus.
 * - `data-group`: a row or a menu, which remembers the element it had.
 * - `data-layer`: covers what is below; the last one has the control.
 * - `data-side`: the side menu.
 */
const F = "[data-f]:not([disabled])";
const memory = new WeakMap<Element, HTMLElement>();
const places = new WeakMap<Element, { group: HTMLElement | null; index: number }>();

export const layer = (): HTMLElement => {
  const all = document.querySelectorAll<HTMLElement>("[data-layer]");
  return all.length ? all[all.length - 1] : document.body;
};
const visible = (e: Element) => e.isConnected && e.getClientRects().length > 0;
const candidates = (root: ParentNode) => Array.from(root.querySelectorAll<HTMLElement>(F)).filter(visible);
const groupOf = (e: Element) => e.closest<HTMLElement>("[data-group]");

export function focus(e: HTMLElement | null | undefined, smooth = true): boolean {
  if (!e || !visible(e)) return false;
  e.focus({ preventScroll: true });
  reveal(e, smooth);
  return true;
}

export function current(): HTMLElement | null {
  const e = document.activeElement as HTMLElement | null;
  return e && e.matches(F) && layer().contains(e) && visible(e) ? e : null;
}

/** Keeps the focused element in the middle, so that what follows can always be seen. */
function reveal(e: HTMLElement, smooth: boolean) {
  const behavior = smooth ? "smooth" : "auto";
  const row = e.closest<HTMLElement>("[data-row]");
  if (row) {
    const r = row.getBoundingClientRect();
    const b = e.getBoundingClientRect();
    row.scrollTo({ left: row.scrollLeft + b.left - r.left - (r.width - b.width) / 2, behavior });
  }
  const page = e.closest<HTMLElement>("[data-page]");
  if (page) {
    const p = page.getBoundingClientRect();
    // A row is shown with its title.
    const b = (e.closest<HTMLElement>("[data-anchor]") ?? e).getBoundingClientRect();
    const top = page.scrollTop + b.top - p.top - Math.max((p.height - b.height) / 2, p.height * 0.06);
    // What is at the beginning is shown from the beginning.
    page.scrollTo({ top: b.bottom - p.top + page.scrollTop < p.height * 0.85 ? 0 : top, behavior });
  }
}

/** First element of the screen, or the one marked with `data-first`. */
export function focusFirst(root: ParentNode = layer()): boolean {
  const all = candidates(root);
  return focus(all.find((e) => e.hasAttribute("data-first")) ?? all.find((e) => !e.closest("[data-side]")) ?? all[0], false);
}

export function focusSide(): boolean {
  const side = layer().querySelector("[data-side]");
  if (!side || !visible(side)) return false;
  const all = candidates(side);
  return focus(all.find((e) => e.getAttribute("aria-current") === "page") ?? all[0]);
}
export const inSide = () => !!current()?.closest("[data-side]");

/** Returns false when there is nothing in that direction. */
export function move(dir: Direction, fast: boolean): boolean {
  const root = layer();
  const from = current();
  if (!from) return focusFirst(root);
  const side = from.closest("[data-side]");
  if (side && dir === "right") {
    const page = root.querySelector<HTMLElement>("[data-page]:not([hidden])");
    const last = page && memory.get(page);
    return (!!last && focus(last)) || focusFirst(page ?? root);
  }
  const group = groupOf(from);
  const at = from.getBoundingClientRect();
  const pick = (list: HTMLElement[]) => {
    const i = nearest(at, list.map((e) => e.getBoundingClientRect()), dir);
    return i < 0 ? undefined : list[i];
  };
  const inside = group && pick(candidates(group).filter((e) => e !== from));
  if (inside) return focus(inside, !fast);
  // The side menu and a row of cards don't let go sideways, except to the menu.
  if (side) return false;
  const horizontal = dir === "left" || dir === "right";
  const outside = pick(candidates(root).filter((e) => e !== from && !(group && group.contains(e)) && !e.closest("[data-side]")));
  if (!outside) return dir === "left" && focusSide();
  const next = groupOf(outside);
  const last = next && !horizontal ? (memory.get(next) ?? next.querySelector<HTMLElement>("[data-first]")) : undefined;
  return (!!last && focus(last, !fast)) || focus(outside, !fast);
}

document.addEventListener("focusin", (e) => {
  const target = e.target as HTMLElement;
  if (!target.matches?.(F)) return;
  const group = groupOf(target);
  const page = target.closest("[data-page]");
  for (const box of [group, page]) if (box) memory.set(box, target);
  if (page) places.set(page, { group, index: group ? candidates(group).indexOf(target) : -1 });
});
/** The pointer of the LG remote chooses what it is over. */
document.addEventListener("mouseover", (e) => {
  const target = (e.target as HTMLElement).closest?.<HTMLElement>(F);
  if (target && target !== document.activeElement && layer().contains(target)) target.focus({ preventScroll: true });
});

/** Back to where it was in the screen, or to what took its place, or to the beginning. */
export function refocus(page: Element | null = layer().querySelector("[data-page]:not([hidden])")): boolean {
  if (page) {
    if (focus(memory.get(page), false)) return true;
    const at = places.get(page);
    if (at?.group && visible(at.group)) {
      const all = candidates(at.group);
      if (focus(all[Math.min(Math.max(at.index, 0), all.length - 1)], false)) return true;
    }
  }
  return focusFirst(page ?? layer());
}
