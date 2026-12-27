import { createEffect, createMemo, createSignal, For, on, Show } from "solid-js";
import type { Album, Card, Category, Episode, Featured, Home as HomeData, Page, Title, TitleFile } from "../../../frontend/src/lib/types";
import { clock, count, episodeCode, runtime, shortDate, today } from "../../../frontend/src/lib/format";
import type { Memory } from "../../../frontend/src/lib/types";
import { api, artwork, thumb } from "../api";
import { Icon } from "../icons";
import { fixedSource } from "../photos";
import { open } from "../screens";
import { AlbumTile, attempt, Button, Empty, Failure, Grid, load, pages, Pick, PlayableTile, PosterTile, Ready, settle, Shelf, Spinner, Tile } from "../ui";

export function Backdrop(p: { image: string | null }) {
  return <Show when={p.image} keyed>{(src) => <div class="backdrop"><img src={artwork(src)} alt="" /></div>}</Show>;
}

export function Home() {
  const home = load(() => api.get<HomeData>("/home"), true);
  const memories = load(() => api.get<Memory[]>("/photos/memories", { date: today() }).catch((): Memory[] => []));
  const year = new Date().getFullYear();
  return (
    <Ready of={home}>
      {(d) => (
        <Show when={Object.values(d()).some((l) => (l as unknown[]).length > 0)} fallback={<Empty title="Your library is empty">Add your folders in the web page of the server, under Libraries.</Empty>}>
          <Show when={d().featured.length}><Showcase titles={d().featured} /></Show>
          <Shelf title="Continue watching" items={d().continue}>{(i) => <PlayableTile item={i} />}</Shelf>
          <Shelf title="Next up" items={d().next_up}>{(i) => <PlayableTile item={i} />}</Shelf>
          <Shelf title="My list" items={d().watchlist}>{(i) => <PosterTile item={i} />}</Shelf>
          <Shelf title="On this day" items={memories.data()}>
            {(m) => (
              <Tile
                shape="wide"
                image={thumb(m.items[0].id, "md", m.items[0].r)}
                title={String(m.year)}
                detail={`${count(year - m.year, "year")} ago · ${count(m.count, "item")}`}
                onSelect={() => open({ page: "photo-list", title: "On this day", filter: { memories: today() } })}
              />
            )}
          </Shelf>
          <Shelf title="Recent movies" items={d().movies}>{(i) => <PosterTile item={i} />}</Shelf>
          <Shelf title="Recent TV shows" items={d().shows}>{(i) => <PosterTile item={i} />}</Shelf>
          <Shelf title="Recent documentaries" items={d().documentaries}>{(i) => <PosterTile item={i} />}</Shelf>
          <Shelf title="Latest photos" items={d().photos}>
            {(photo, i) => <Tile shape="square" title="" image={thumb(photo.id, "sm", photo.r)} badge={photo.v ? <Icon name="play" /> : undefined} onSelect={() => open({ page: "viewer", photos: fixedSource(d().photos), index: i() })} />}
          </Shelf>
          <Shelf title="Recent albums" items={d().albums}>{(a: Album) => <AlbumTile item={a} />}</Shelf>
        </Show>
      )}
    </Ready>
  );
}

function Showcase(p: { titles: Featured[] }) {
  const [chosen, setChosen] = createSignal(0);
  const t = () => p.titles[chosen()] ?? p.titles[0];
  return (
    <section class="showcase" data-anchor>
      <Backdrop image={t().backdrop} />
      <h1 classList={{ long: t().title.length > 30 }}>{t().title}</h1>
      <Facts rating={t().rating} parts={[t().year > 0 && String(t().year), t().kind === "show" ? count(t().total, "episode") : t().runtime ? runtime(t().runtime! * 60) : null, t().genres.slice(0, 3).join(", ")]} />
      <p class="overview">{t().overview}</p>
      <div class="buttons" data-group>
        <Show when={t().kind === "movie" && t().file_id !== null}>
          <Button label="Play" icon="play" main first onSelect={() => open({ page: "watch", file: t().file_id! })} />
        </Show>
        <Button label={t().kind === "show" ? "Episodes" : "Details"} main={t().kind === "show"} first={t().kind === "show"} onSelect={() => open({ page: "title", id: t().id })} />
        <div class="dots">
          <For each={p.titles}>
            {(x, i) => <button type="button" data-f aria-label={x.title} classList={{ chosen: i() === chosen() }} onFocus={() => setChosen(i())} onClick={() => open({ page: "title", id: x.id })} />}
          </For>
        </div>
      </div>
    </section>
  );
}

const Facts = (p: { rating: number; parts: (string | null | false | undefined)[] }) => (
  <p class="facts">
    <Show when={p.rating > 0}><span class="rating"><Icon name="star" />{p.rating.toFixed(1)}</span></Show>
    <For each={p.parts.filter(Boolean)}>{(x) => <span>{x}</span>}</For>
  </p>
);

const NAMES: Record<Category, string> = { movies: "Movies", shows: "TV shows", documentaries: "Documentaries" };
const SORTS: [string, string][] = [["title", "Title"], ["added", "Recently added"], ["year", "Year"], ["rating", "Rating"]];

export function Titles(p: { category: Category }) {
  const [sort, setSort] = createSignal("title");
  const [genre, setGenre] = createSignal("");
  const [unwatched, setUnwatched] = createSignal(false);
  const genres = load(() => api.get<string[]>("/titles/genres", { category: p.category }));
  const list = pages<Card>((cursor) => api.get<Page<Card>>("/titles", { category: p.category, sort: sort(), genre: genre(), unwatched: unwatched(), limit: 100, cursor }));
  createEffect(on(list.ready, (r) => r && requestAnimationFrame(settle)));
  return (
    <>
      <header class="top">
        <h1>{NAMES[p.category]}<Show when={list.total()}><small>{list.total()!.toLocaleString()}</small></Show></h1>
        <div class="buttons" data-group>
          <Pick title="Sort by" label={SORTS.find(([k]) => k === sort())![1]} choices={() => SORTS.map(([k, label]) => ({ label, chosen: k === sort(), onSelect: () => setSort(k) }))} />
          <Show when={genres.data()?.length}>
            <Pick title="Genre" label={genre() || "All genres"} choices={() => ["", ...genres.data()!].map((g) => ({ label: g || "All genres", chosen: g === genre(), onSelect: () => setGenre(g) }))} />
          </Show>
          <Button label="Unwatched" active={unwatched()} icon={unwatched() ? "check" : undefined} onSelect={() => setUnwatched((v) => !v)} />
        </div>
      </header>
      <Show when={list.ready()} fallback={<Show when={list.error()} fallback={<Spinner />}><Failure error={list.error()} retry={list.reload} /></Show>}>
        <Show when={list.items().length} fallback={<Empty title="Nothing here">{genre() || unwatched() ? "Try with other filters." : "Titles appear when the server finds them."}</Empty>}>
          <Grid groups={[["", list.items().length]]} columns={7} height={420} onRange={(_, to) => to > list.items().length - 30 && list.more()}>
            {(i) => <Show when={list.items()[i]}>{(item) => <PosterTile item={item()} />}</Show>}
          </Grid>
        </Show>
      </Show>
    </>
  );
}

const pick = (files: TitleFile[]) => files.find((f) => f.position_ms > 0) ?? files[0];

export function TitlePage(p: { id: number }) {
  const title = load(() => api.get<Title>(`/titles/${p.id}`), true);
  return <Ready of={title}>{(t) => <Detail t={t()} reload={title.reload} />}</Ready>;
}

function Detail(p: { t: Title; reload: () => void }) {
  const files = createMemo(() => {
    const map = new Map<number, TitleFile[]>();
    p.t.files.forEach((f) => f.episode_id !== null && map.set(f.episode_id, [...(map.get(f.episode_id) ?? []), f]));
    return map;
  });
  const show = () => p.t.kind === "show";
  const next = createMemo(() => {
    // Specials don't take part in "what's next".
    const all = p.t.episodes.filter((e) => e.season > 0).concat(p.t.episodes.filter((e) => e.season === 0));
    const has = (e: Episode, f: (x: TitleFile) => boolean) => files().get(e.id)?.some(f);
    return all.find((e) => has(e, (f) => f.position_ms > 0)) ?? all.find((e) => !has(e, (f) => f.watched)) ?? all[0];
  });
  const file = () => (show() ? next() && pick(files().get(next()!.id) ?? []) : pick(p.t.files));
  const resume = () => (file()?.position_ms ?? 0) > 0;
  const watched = () => p.t.files.length > 0 && p.t.files.every((f) => f.watched);
  const minutes = () => p.t.runtime ?? (!show() && file() ? file()!.duration_ms / 60_000 : 0);
  const seasons = createMemo(() => [...new Set(p.t.episodes.map((e) => e.season))].sort((a, b) => (a || 1e6) - (b || 1e6)), undefined, { equals: (a, b) => a.join() === b.join() });
  const [season, setSeason] = createSignal(next()?.season ?? 1);
  const seasonName = (n: number) => p.t.seasons.find((s) => s.number === n)?.name ?? (n === 0 ? "Specials" : `Season ${n}`);
  const mark = (body: object) => void attempt(() => api.post(`/titles/${p.t.id}/watched`, body)).then(p.reload);
  return (
    <>
      <Backdrop image={p.t.backdrop} />
      <section class="hero" data-anchor>
        <Show when={p.t.poster}><img class="poster" src={artwork(p.t.poster!)} alt="" /></Show>
        <div>
          <h1 classList={{ long: p.t.title.length > 30 }}>{p.t.title}</h1>
          <Facts rating={p.t.rating} parts={[p.t.year > 0 && String(p.t.year), minutes() > 0 && runtime(minutes() * 60), show() && count(p.t.episodes.length, "episode"), p.t.certification, p.t.genres.slice(0, 3).join(", ")]} />
          <p class="overview">{p.t.overview}</p>
          <div class="buttons" data-group>
            <Show when={file()}>
              <Button
                label={`${resume() ? `Resume from ${clock(file()!.position_ms / 1000)}` : "Play"}${show() && next() ? ` ${episodeCode(next()!.season, next()!.number)}` : ""}`}
                icon="play"
                main
                first
                onSelect={() => open({ page: "watch", file: file()!.id })}
              />
            </Show>
            <Show when={resume()}><Button label="Start over" icon="restart" onSelect={() => open({ page: "watch", file: file()!.id, start: 0 })} /></Show>
            <Button
              label={p.t.watchlist ? "In my list" : "My list"}
              icon="list"
              filled={p.t.watchlist}
              onSelect={() => void attempt(() => api.put(`/titles/${p.t.id}/watchlist`, { listed: !p.t.watchlist })).then(p.reload)}
            />
            <Button label={watched() ? "Watched" : "Mark as watched"} icon="check" active={watched()} onSelect={() => mark({ watched: !watched() })} />
          </div>
        </div>
      </section>
      <Show when={show()}>
        <Show when={seasons().length > 1}>
          <div class="buttons tabs" data-group>
            <For each={seasons()}>{(n) => <Button label={seasonName(n)} active={n === season()} onSelect={() => setSeason(n)} />}</For>
          </div>
        </Show>
        <div class="episodes" data-group>
          <For each={p.t.episodes.filter((e) => e.season === season()).map((e) => e.id)}>
            {(id) => {
              const e = () => p.t.episodes.find((x) => x.id === id)!;
              const f = () => pick(files().get(id) ?? []);
              return (
                <button type="button" data-f class="episode" disabled={!f()} onClick={() => open({ page: "watch", file: f()!.id })}>
                  <span class="frame">
                    <img src={e().still ? artwork(e().still!) : f() ? thumb(f()!.id, "md") : ""} alt="" />
                    <Show when={f()?.watched}><span class="badge"><Icon name="check" /></span></Show>
                    <Show when={f() && f()!.position_ms > 0}><span class="progress"><i style={{ width: `${(f()!.position_ms / f()!.duration_ms) * 100}%` }} /></span></Show>
                  </span>
                  <span class="about">
                    <b>{e().number}. {e().name ?? `Episode ${e().number}`}</b>
                    <small>{[e().air_date && shortDate(e().air_date!), f() && f()!.duration_ms > 0 && runtime(f()!.duration_ms / 1000)].filter(Boolean).join(" · ")}</small>
                    <span>{e().overview}</span>
                  </span>
                </button>
              );
            }}
          </For>
        </div>
      </Show>
      <Show when={!show() && p.t.files.length > 1}>
        <Shelf title="Versions" items={p.t.files}>
          {(f) => <Button label={[f.quality, runtime(f.duration_ms / 1000)].filter(Boolean).join(" · ") || "Play"} icon="play" onSelect={() => open({ page: "watch", file: f.id })} />}
        </Shelf>
      </Show>
      <Shelf title="Cast" items={p.t.cast}>{(c) => <Tile shape="round" icon="person" image={c.photo && artwork(c.photo)} title={c.name} detail={c.role} onSelect={() => undefined} />}</Shelf>
    </>
  );
}
