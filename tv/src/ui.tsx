import {
  createContext, createEffect, createMemo, createSignal, For, onCleanup, onMount, Show, untrack, useContext,
  type Accessor, type JSX, type ParentProps,
} from "solid-js";
import { Portal } from "solid-js/web";
import type { Album, Artist, Card, Page, Playable, Track } from "../../frontend/src/lib/types";
import { buildRows, rowAt, type Bucket, type Row } from "../../frontend/src/lib/timeline";
import { hue } from "../../frontend/src/lib/radio";
import { clock, episodeCode } from "../../frontend/src/lib/format";
import { api, artwork, errorText, thumb } from "./api";
import { focus, focusFirst, layer, refocus } from "./focus";
import { Icon, type IconName } from "./icons";
import { open } from "./screens";

/** Pixels of a length designed for a screen 1920 wide. */
export const px = (n: number) => (n * window.innerWidth) / 1920;

// Messages --------------------------------------------------------------------
const [message, setMessage] = createSignal<string | null>(null);
let hide: ReturnType<typeof setTimeout>;
export function toast(text: string) {
  setMessage(text);
  clearTimeout(hide);
  hide = setTimeout(() => setMessage(null), 4500);
}
export const Toast = () => (
  <Show when={message()}>
    <div class="toast" role="status">{message()}</div>
  </Show>
);
export async function attempt(run: () => Promise<unknown>, done?: string): Promise<boolean> {
  try {
    await run();
    if (done) toast(done);
    return true;
  } catch (e) {
    toast(errorText(e));
    return false;
  }
}

// Data ------------------------------------------------------------------------
/** Whether the screen is the one being shown, and not one waiting below. */
export const Active = createContext<Accessor<boolean>>(() => true);

export interface Loaded<T> {
  data: Accessor<T | undefined>;
  error: Accessor<unknown>;
  reload: () => void;
}
/** Asks the server, and again when `run` depends on something that changed. `live`: also when coming back to the screen. */
export function load<T>(run: () => Promise<T>, live = false): Loaded<T> {
  const active = useContext(Active);
  const [data, setData] = createSignal<T>();
  const [error, setError] = createSignal<unknown>();
  const [turn, again] = createSignal(0);
  let last = 0;
  let loaded = false;
  let before = "";
  createEffect(() => {
    turn();
    if (live && !active() && loaded) return;
    const mine = ++last;
    run().then(
      (d) => {
        if (mine !== last) return;
        loaded = true;
        setError(undefined);
        // Nothing is drawn again, nor the focus lost, for the same answer.
        const text = live ? JSON.stringify(d) : "";
        if (live && text === before) return;
        before = text;
        setData(() => d);
      },
      (e: unknown) => mine === last && setError(() => e),
    );
  });
  onCleanup(() => last++);
  return { data, error, reload: () => again((n) => n + 1) };
}

/** A long list that is asked for in pages. */
export function pages<T>(run: (cursor?: string) => Promise<Page<T>>) {
  const [items, setItems] = createSignal<T[]>([]);
  const [total, setTotal] = createSignal<number | null>(null);
  const [error, setError] = createSignal<unknown>();
  const [ready, setReady] = createSignal(false);
  let next: string | null = null;
  let busy = false;
  let turn = 0;
  const ask = async (mine: number, cursor?: string) => {
    busy = true;
    try {
      const page = await run(cursor);
      if (mine !== turn) return;
      setItems((all) => (cursor ? [...all, ...page.items] : page.items));
      if (!cursor) setTotal(page.total ?? null);
      next = page.next;
      setReady(true);
      setError(undefined);
    } catch (e) {
      if (mine === turn) setError(() => e);
    } finally {
      if (mine === turn) busy = false;
    }
  };
  const reload = () => {
    next = null;
    setReady(false);
    void ask(++turn);
  };
  createEffect(() => {
    next = null;
    setReady(false);
    // What the first request reads is what makes it start again.
    const mine = ++turn;
    void ask(mine);
  });
  return { items, total, error, ready, reload, more: () => void (next && !busy && ask(turn, next)) };
}

// Pieces ----------------------------------------------------------------------
export const Spinner = () => <div class="spinner" role="progressbar" aria-label="Loading" />;

export const Failure = (p: { error: unknown; retry: () => void }) => (
  <div class="notice">
    <p>{errorText(p.error)}</p>
    <Button label="Try again" icon="restart" onSelect={p.retry} first />
  </div>
);
export const Empty = (p: ParentProps<{ title: string }>) => (
  <div class="notice">
    <h2>{p.title}</h2>
    <p>{p.children}</p>
  </div>
);

/** Shows what was loaded; the focus goes to it when nothing else had it. */
export function Ready<T>(p: { of: Loaded<T>; children: (data: Accessor<T>) => JSX.Element }) {
  const active = useContext(Active);
  createEffect(() => {
    if (p.of.data() === undefined && p.of.error() === undefined) return;
    if (untrack(active)) requestAnimationFrame(settle);
  });
  return (
    <Show when={p.of.data() !== undefined} fallback={<Show when={p.of.error()} fallback={<Spinner />}><Failure error={p.of.error()} retry={p.of.reload} /></Show>}>
      {p.children(p.of.data as Accessor<T>)}
    </Show>
  );
}
/** Puts the focus somewhere if the element that had it is gone. */
export function settle() {
  const e = document.activeElement;
  if (!e || e === document.body || !layer().contains(e) || !e.getClientRects().length) refocus();
}

export const Button = (p: { label: string; icon?: IconName; filled?: boolean; onSelect: () => void; main?: boolean; first?: boolean; only?: boolean; active?: boolean; disabled?: boolean }) => (
  <button
    type="button"
    data-f
    data-first={p.first ? "" : undefined}
    disabled={p.disabled}
    aria-label={p.label}
    aria-pressed={p.active}
    class="button"
    classList={{ main: p.main, only: p.only, active: p.active }}
    onClick={() => p.onSelect()}
  >
    <Show when={p.icon}><Icon name={p.icon!} filled={p.filled} /></Show>
    <Show when={!p.only}><span>{p.label}</span></Show>
  </button>
);

/** A picture that appears when it has arrived, over a sign of what it is. */
export function Picture(p: { src: string | null | undefined; icon?: IconName; name?: string; class?: string }) {
  const [state, setState] = createSignal<"" | "ready" | "missing">("");
  createEffect(() => {
    void p.src;
    setState("");
  });
  return (
    <span class={`picture ${p.class ?? ""}`} style={p.name && !p.src ? { background: `linear-gradient(135deg, hsl(${hue(p.name)}, 45%, 38%), hsl(${hue(p.name)}, 50%, 20%))` } : undefined}>
      <Show when={!p.src || state() === "missing"}>
        <Show when={p.name} fallback={<Icon name={p.icon ?? "photos"} />}><b>{p.name}</b></Show>
      </Show>
      <Show when={p.src && state() !== "missing"}>
        <img src={p.src!} alt="" decoding="async" class={state()} onLoad={() => setState("ready")} onError={() => setState("missing")} />
      </Show>
    </span>
  );
}

export function Tile(p: { image: string | null | undefined; icon?: IconName; sign?: string; shape: "poster" | "wide" | "square" | "round"; title: string; detail?: string | null; progress?: number; badge?: JSX.Element; onSelect: () => void }) {
  return (
    <button type="button" data-f class={`tile ${p.shape}`} onClick={() => p.onSelect()}>
      <span class="frame">
        <Picture src={p.image} icon={p.icon} name={p.sign} />
        <Show when={p.badge}><span class="badge">{p.badge}</span></Show>
        <Show when={p.progress}><span class="progress"><i style={{ width: `${Math.min(p.progress! * 100, 100)}%` }} /></span></Show>
      </span>
      <span class="name">{p.title}</span>
      <Show when={p.detail !== undefined}><span class="detail">{p.detail || " "}</span></Show>
    </button>
  );
}

export const PosterTile = (p: { item: Card }) => (
  <Tile
    shape="poster"
    icon={p.item.kind === "show" ? "shows" : "movies"}
    image={p.item.poster ? artwork(p.item.poster) : p.item.thumb_file ? thumb(p.item.thumb_file, "md") : null}
    title={p.item.title}
    detail={p.item.year > 0 ? String(p.item.year) : ""}
    badge={p.item.total > 0 && p.item.watched >= p.item.total ? <Icon name="check" /> : p.item.kind === "show" && p.item.total > p.item.watched ? p.item.total - p.item.watched : undefined}
    onSelect={() => open({ page: "title", id: p.item.id })}
  />
);
export const PlayableTile = (p: { item: Playable }) => (
  <Tile
    shape="wide"
    icon="movies"
    image={p.item.still ? artwork(p.item.still) : p.item.backdrop ? artwork(p.item.backdrop) : thumb(p.item.file_id, "md")}
    title={p.item.title}
    detail={p.item.season !== null && p.item.number !== null ? [episodeCode(p.item.season, p.item.number), p.item.episode].filter(Boolean).join(" · ") : p.item.position_ms > 0 ? `${clock((p.item.duration_ms - p.item.position_ms) / 1000)} left` : ""}
    progress={p.item.duration_ms ? p.item.position_ms / p.item.duration_ms : 0}
    onSelect={() => open({ page: "watch", file: p.item.file_id })}
  />
);
export const AlbumTile = (p: { item: Album }) => (
  <Tile shape="square" icon="album" image={p.item.cover && artwork(p.item.cover)} title={p.item.title} detail={p.item.artist} onSelect={() => open({ page: "album", id: p.item.id })} />
);
export const ArtistTile = (p: { item: Artist }) => (
  <Tile
    shape="round"
    icon="person"
    image={p.item.image ? artwork(p.item.image) : p.item.cover ? artwork(p.item.cover) : null}
    title={p.item.name}
    onSelect={() => open({ page: "artist", id: p.item.id })}
  />
);

/** A row that scrolls sideways. */
export function Shelf<T>(p: { title: string; items: T[] | undefined; children: (item: T, i: Accessor<number>) => JSX.Element }) {
  // The cards that didn't change stay, with the focus if they have it.
  const known = new Map<string, T>();
  const items = createMemo(() =>
    p.items?.map((x) => {
      const key = JSON.stringify(x);
      if (!known.has(key)) known.set(key, x);
      return known.get(key)!;
    }),
  );
  return (
    <Show when={items()?.length}>
      <section class="shelf" data-anchor>
        <h2>{p.title}</h2>
        <div class="row" data-row data-group>
          <For each={items()}>{p.children}</For>
        </div>
      </section>
    </Show>
  );
}

// Long lists ------------------------------------------------------------------
const numbers = (from: number, count: number) => Array.from({ length: count }, (_, i) => from + i);

/** Only creates what is near the screen: a list may have tens of thousands of elements. */
export function Grid(p: {
  groups: Bucket[];
  columns: number;
  /** Height of a row with its margin, for a screen 1920 wide. */
  height: number;
  header?: (day: string) => string;
  onRange?: (from: number, to: number) => void;
  children: (index: number) => JSX.Element;
}) {
  let box!: HTMLDivElement;
  const HEADER = 84;
  const [view, setView] = createSignal({ top: 0, height: window.innerHeight });
  const rows = createMemo(() => {
    const cell = px(p.height);
    return buildRows(p.groups, p.columns, cell, 0, p.header ? px(HEADER) : 0);
  });
  /** Numbers of the rows, so that the ones already there stay when the list grows. */
  const shown = createMemo(
    () => {
      const all = rows();
      if (!all.length) return [];
      const { top, height } = view();
      const first = Math.max(rowAt(all, top - height) - 1, 0);
      return numbers(first, rowAt(all, top + height * 2) - first + 1);
    },
    undefined,
    { equals: (a, b) => a.length === b.length && a[0] === b[0] },
  );
  createEffect(() => {
    const items = shown().map((n) => rows()[n]).filter((r) => r?.kind === "items");
    if (items.length) p.onRange?.(items[0].start, items[items.length - 1].start + items[items.length - 1].count - 1);
  });
  onMount(() => {
    const page = box.closest<HTMLElement>("[data-page]")!;
    let asked = 0;
    const read = () => {
      asked = 0;
      if (!page.clientHeight) return;
      const top = page.getBoundingClientRect().top - box.getBoundingClientRect().top;
      setView({ top, height: page.clientHeight });
    };
    const scroll = () => (asked ||= requestAnimationFrame(read));
    page.addEventListener("scroll", scroll, { passive: true });
    read();
    onCleanup(() => page.removeEventListener("scroll", scroll));
  });
  const height = () => {
    const last = rows()[rows().length - 1];
    return last ? last.top + last.height : 0;
  };
  return (
    <div ref={box} class="grid" style={{ height: `${height()}px` }}>
      <For each={shown()}>
        {(n) => {
          const r = createMemo<Row>((old) => rows()[n] ?? old!);
          return (
            <Show when={r().kind === "items"} fallback={<Show when={p.header}><h2 class="header" style={{ top: `${r().top}px` }}>{p.header!(r().day)}</h2></Show>}>
              <div class="line" style={{ top: `${r().top}px`, "grid-template-columns": `repeat(${p.columns}, 1fr)` }}>
                <For each={numbers(r().start, r().count)}>{(i) => p.children(i)}</For>
              </div>
            </Show>
          );
        }}
      </For>
    </div>
  );
}

// Choosing --------------------------------------------------------------------
export interface Choice {
  label: string;
  detail?: string;
  chosen?: boolean;
  onSelect: () => void;
}
/** Covers what is below. Going back with the remote closes it. */
export function Layer(p: ParentProps<{ class: string; onClose: () => void }>) {
  let box!: HTMLDivElement;
  const before = document.activeElement as HTMLElement | null;
  onMount(() => {
    layers.push(p.onClose);
    focusFirst(box);
  });
  onCleanup(() => {
    const i = layers.lastIndexOf(p.onClose);
    if (i >= 0) layers.splice(i, 1);
    queueMicrotask(() => focus(before, false) || settle());
  });
  return (
    <Portal>
      <div ref={box} class={p.class} data-layer role="dialog" onClick={(e) => e.target === e.currentTarget && p.onClose()}>
        {p.children}
      </div>
    </Portal>
  );
}
/** What going back does before leaving the screen, the last one first. */
export const layers: (() => void)[] = [];

export const Menu = (p: { title: string; choices: Choice[]; onClose: () => void }) => (
  <Layer class="shade" onClose={p.onClose}>
    <div class="menu" data-group data-page>
      <h2>{p.title}</h2>
      <For each={p.choices}>
        {(c) => (
          <button type="button" data-f data-first={c.chosen ? "" : undefined} class="choice" onClick={() => { p.onClose(); c.onSelect(); }}>
            <span class="mark"><Show when={c.chosen}><Icon name="check" /></Show></span>
            <span>
              {c.label}
              <Show when={c.detail}><small>{c.detail}</small></Show>
            </span>
          </button>
        )}
      </For>
    </div>
  </Layer>
);

/** A button that opens a list to choose from. */
export function Pick(p: { title: string; label: string; icon?: IconName; choices: () => Choice[] }) {
  const [opened, setOpened] = createSignal(false);
  return (
    <>
      <Button label={p.label} icon={p.icon} onSelect={() => setOpened(true)} />
      <Show when={opened()}><Menu title={p.title} choices={p.choices()} onClose={() => setOpened(false)} /></Show>
    </>
  );
}

/** Text is only written after choosing it: getting the focus would open the keyboard of the TV when passing by. */
export function TextField(p: { label: string; value: string; password?: boolean; first?: boolean; onInput: (v: string) => void; onDone?: () => void }) {
  const [writing, setWriting] = createSignal(false);
  let input!: HTMLInputElement;
  let button!: HTMLButtonElement;
  const finish = (done: boolean) => {
    if (!writing()) return;
    setWriting(false);
    focus(button, false);
    if (done) p.onDone?.();
  };
  return (
    <div class="field">
      <button ref={button} type="button" data-f data-first={p.first ? "" : undefined} hidden={writing()} onClick={() => { setWriting(true); input.focus(); }}>
        <Show when={p.value} fallback={<span class="hint">{p.label}</span>}>{p.password ? "•".repeat(p.value.length) : p.value}</Show>
      </button>
      <input
        ref={input}
        hidden={!writing()}
        type={p.password ? "password" : "text"}
        aria-label={p.label}
        placeholder={p.label}
        value={p.value}
        autocomplete="off"
        onInput={(e) => p.onInput(e.currentTarget.value)}
        onBlur={() => finish(false)}
        onKeyDown={(e) => {
          // 65376 and 65385: accept and cancel in the keyboard of Samsung.
          const done = e.keyCode === 13 || e.keyCode === 65376;
          if (done || [27, 461, 10009, 65385, 38, 40].includes(e.keyCode)) {
            e.preventDefault();
            finish(done);
          }
          e.stopPropagation();
        }}
      />
    </div>
  );
}

export const trackDetail = (t: Track) => [t.artist, t.album].filter(Boolean).join(" · ");
export const once = <T,>(path: string, params = {}) => () => api.get<T>(path, params);
