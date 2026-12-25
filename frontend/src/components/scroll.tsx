import { useVirtualizer } from "@tanstack/react-virtual";
import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type ReactNode,
  type RefObject,
} from "react";

/** The element that scrolls the current page. */
export const ScrollContext = createContext<RefObject<HTMLElement | null>>({ current: null });

/** Width of an element and its distance from the top of the scrolled content. */
export function useBox<T extends HTMLElement>() {
  const scroll = useContext(ScrollContext);
  const ref = useRef<T>(null);
  const [box, setBox] = useState({ width: 0, top: 0 });
  const measure = useCallback(() => {
    const el = ref.current;
    const root = scroll.current;
    if (!el || !root) return;
    const width = el.clientWidth;
    const top = el.getBoundingClientRect().top - root.getBoundingClientRect().top + root.scrollTop;
    setBox((b) => (b.width === width && Math.abs(b.top - top) < 1 ? b : { width, top }));
  }, [scroll]);
  useLayoutEffect(() => {
    measure();
    const observer = new ResizeObserver(measure);
    if (ref.current) observer.observe(ref.current);
    // Content above may change height without resizing this element.
    if (ref.current?.parentElement) observer.observe(ref.current.parentElement);
    return () => observer.disconnect();
  }, [measure]);
  return { ref, ...box };
}

interface GridProps<T> {
  items: T[];
  /** Smallest cell width; columns are derived from it. */
  minWidth: number;
  /** Height of a cell given its width. */
  height: (width: number) => number;
  gap?: number;
  render: (item: T, index: number) => ReactNode;
  itemKey: (item: T) => string | number;
  /** Called when the end gets close. */
  onEnd?: () => void;
}

/** Virtualised responsive grid: only visible rows are in the DOM. */
export function VirtualGrid<T>({ items, minWidth, height, gap = 16, render, itemKey, onEnd }: GridProps<T>) {
  const scroll = useContext(ScrollContext);
  const { ref, width, top } = useBox<HTMLDivElement>();
  // Phones show three small covers per row, or two larger ones.
  const columns = Math.max(minWidth < 150 ? 3 : minWidth < 300 ? 2 : 1, Math.floor((width + gap) / (minWidth + gap)));
  const cell = (width - gap * (columns - 1)) / columns;
  const row = height(cell) + gap;
  const rows = width ? Math.ceil(items.length / columns) : 0;
  const v = useVirtualizer({
    count: rows,
    getScrollElement: () => scroll.current,
    estimateSize: () => row,
    overscan: 3,
    scrollMargin: top,
  });
  useEffect(() => v.measure(), [v, row]);
  const visible = v.getVirtualItems();
  const last = visible.at(-1)?.index ?? -1;
  useEffect(() => {
    if (last >= 0 && last >= rows - 4) onEnd?.();
  }, [last, rows, onEnd]);
  return (
    <div ref={ref} className="relative" style={{ height: v.getTotalSize() }}>
      {visible.map((r) => (
        <div
          key={r.key}
          className="absolute inset-x-0 grid"
          style={{
            transform: `translateY(${r.start - top}px)`,
            gridTemplateColumns: `repeat(${columns}, minmax(0, 1fr))`,
            columnGap: gap,
          }}
        >
          {items.slice(r.index * columns, (r.index + 1) * columns).map((item, i) => (
            <div key={itemKey(item)}>{render(item, r.index * columns + i)}</div>
          ))}
        </div>
      ))}
    </div>
  );
}

/** Virtualised list with fixed row height. */
export function VirtualList<T>({
  items,
  rowHeight,
  render,
  itemKey,
  onEnd,
}: {
  items: T[];
  rowHeight: number;
  render: (item: T, index: number) => ReactNode;
  itemKey: (item: T, index: number) => string | number;
  onEnd?: () => void;
}) {
  const scroll = useContext(ScrollContext);
  const { ref, top } = useBox<HTMLDivElement>();
  const v = useVirtualizer({
    count: items.length,
    getScrollElement: () => scroll.current,
    estimateSize: () => rowHeight,
    overscan: 12,
    scrollMargin: top,
  });
  const visible = v.getVirtualItems();
  const last = visible.at(-1)?.index ?? -1;
  useEffect(() => {
    if (last >= 0 && last >= items.length - 20) onEnd?.();
  }, [last, items.length, onEnd]);
  return (
    <div ref={ref} className="relative" style={{ height: v.getTotalSize() }}>
      {visible.map((r) => (
        <div
          key={itemKey(items[r.index], r.index)}
          className="absolute inset-x-0"
          style={{ height: rowHeight, transform: `translateY(${r.start - top}px)` }}
        >
          {render(items[r.index], r.index)}
        </div>
      ))}
    </div>
  );
}
