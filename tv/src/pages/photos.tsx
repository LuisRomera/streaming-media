import { createEffect, createSignal, onCleanup, Show } from "solid-js";
import { groupBuckets } from "../../../frontend/src/lib/timeline";
import type { PhotoAlbum } from "../../../frontend/src/lib/types";
import { count, dateTimeLabel, monthLabel, today } from "../../../frontend/src/lib/format";
import { api, thumb } from "../api";
import { Icon } from "../icons";
import { useKeys } from "../keys";
import { photoSource, type PhotoFilter, type PhotoSource } from "../photos";
import { back, open } from "../screens";
import { Button, Empty, Grid, load, Ready, Tile } from "../ui";

function Timeline(p: { filter: PhotoFilter; empty: string }) {
  const { buckets, source } = photoSource(p.filter);
  return (
    <Ready of={buckets}>
      {(list) => (
        <Show when={source.count()} fallback={<Empty title={p.empty} />}>
          <Grid groups={groupBuckets(list().map(([d, n]) => [d, n]), "month")} columns={8} height={222} header={monthLabel} onRange={source.need}>
            {(i) => (
              <button type="button" data-f class="photo" aria-label="Open" onClick={() => open({ page: "viewer", photos: source, index: i })}>
                <Show when={source.get(i)}>
                  {(photo) => (
                    <>
                      <img src={thumb(photo().id, "sm", photo().r)} alt="" decoding="async" />
                      <Show when={photo().v}><span class="badge"><Icon name="play" /></span></Show>
                      <Show when={photo().f}><span class="loved">♥</span></Show>
                    </>
                  )}
                </Show>
              </button>
            )}
          </Grid>
        </Show>
      )}
    </Ready>
  );
}

export const Photos = () => (
  <>
    <header class="top">
      <h1>Photos</h1>
      <div class="buttons" data-group>
        <Button label="Favorites" icon="heart" first onSelect={() => open({ page: "photo-list", title: "Favorites", filter: { favorite: true } })} />
        <Button label="Albums" icon="album" onSelect={() => open({ page: "photo-albums" })} />
        <Button label="On this day" onSelect={() => open({ page: "photo-list", title: "On this day", filter: { memories: today() } })} />
        <Button label="Videos" icon="movies" onSelect={() => open({ page: "photo-list", title: "Videos", filter: { video: true } })} />
      </div>
    </header>
    <Timeline filter={{}} empty="No photos yet" />
  </>
);
export const PhotoList = (p: { title: string; filter: PhotoFilter }) => (
  <>
    <header class="top"><h1>{p.title}</h1></header>
    <Timeline filter={p.filter} empty="Nothing here yet" />
  </>
);
export function PhotoAlbums() {
  const list = load(() => api.get<PhotoAlbum[]>("/photos/albums"), true);
  return (
    <>
      <header class="top"><h1>Albums</h1></header>
      <Ready of={list}>
        {(all) => (
          <Show when={all().length} fallback={<Empty title="No albums">Create them in the web page or in the applications.</Empty>}>
            <Grid groups={[["", all().length]]} columns={5} height={340}>
              {(i) => <Tile shape="wide" image={all()[i].cover !== null ? thumb(all()[i].cover!, "md") : null} title={all()[i].name} detail={count(all()[i].count, "item")} onSelect={() => open({ page: "photo-list", title: all()[i].name, filter: { album: all()[i].id } })} />}
            </Grid>
          </Show>
        )}
      </Ready>
    </>
  );
}

/** One at a time. OK starts and stops the slideshow, or plays a video. */
export function Viewer(p: { photos: PhotoSource; index: number }) {
  const [index, setIndex] = createSignal(p.index);
  const [playing, setPlaying] = createSignal(false);
  const [shown, setShown] = createSignal(true);
  const photo = () => p.photos.get(index());
  let hide: ReturnType<typeof setTimeout>;
  const wake = () => {
    setShown(true);
    clearTimeout(hide);
    hide = setTimeout(() => setShown(false), 3500);
  };
  wake();
  const go = (by: number) => {
    const n = p.photos.count();
    if (n) setIndex((i) => (playing() ? (i + by + n) % n : Math.min(Math.max(i + by, 0), n - 1)));
  };
  createEffect(() => {
    p.photos.need(index() - 3, Math.min(index() + 3, p.photos.count() - 1));
    // The next ones, so that changing doesn't wait.
    for (const i of [index() + 1, index() - 1]) {
      const next = p.photos.get(i);
      if (next && !next.v) new Image().src = thumb(next.id, "lg", next.r);
    }
  });
  createEffect(() => {
    if (!playing()) return;
    index();
    const t = setTimeout(() => go(1), 6000);
    onCleanup(() => clearTimeout(t));
  });
  onCleanup(() => clearTimeout(hide));
  const choose = () => {
    const now = photo();
    if (now?.v && !playing()) open({ page: "watch", file: now.id, start: 0 });
    else setPlaying((v) => !v), wake();
  };
  useKeys((key) => {
    if (key === "left" || key === "right") go(key === "right" ? 1 : -1), setPlaying(false), wake();
    else if (key === "up" || key === "down") wake();
    else if (key === "ok" || key === "toggle") choose();
    else if (key === "play") setPlaying(true);
    else if (key === "pause" || key === "stop") setPlaying(false);
    else if (key === "back" && playing()) setPlaying(false), wake();
    else if (key === "back") back();
    else return false;
    return true;
  });
  return (
    <div class="viewer" onMouseMove={wake} onWheel={(e) => go(e.deltaY > 0 ? 1 : -1)}>
      <Show when={photo()} keyed>
        {(x) => (
          <>
            <img class="soft" src={thumb(x.id, "sm", x.r)} alt="" />
            <img class="sharp" classList={{ moving: playing() }} src={thumb(x.id, x.v ? "md" : "lg", x.r)} alt="" onLoad={(e) => e.currentTarget.classList.add("ready")} />
            <Show when={x.v}><span class="big"><Icon name="play" /></span></Show>
          </>
        )}
      </Show>
      <button type="button" data-f class="cover" aria-label={photo()?.v ? "Play the video" : "Slideshow"} onClick={choose} />
      <div class="caption" classList={{ shown: shown() }}>
        <span>{photo()?.t ? dateTimeLabel(photo()!.t!) : ""}</span>
        <span>{photo()?.v ? "OK to play" : playing() ? "Slideshow · OK to stop" : "OK for a slideshow"}</span>
        <span>{(index() + 1).toLocaleString()} / {p.photos.count().toLocaleString()}</span>
      </div>
    </div>
  );
}
